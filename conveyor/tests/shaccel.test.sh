#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the Bash builtins for Linux test runs (tools/sh-accel/): the loader that compiles and enables them,
# load.sh, and the builtins subreaper and stdb_rpc (conveyor_builtins.c). Linux only, with gcc: elsewhere the loader
# loads nothing, which t_shaccelload checks on any host.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Whether this host can build the builtins: Linux with gcc.
shaccel_host() { [ "$(uname -s)" = Linux ] && command -v gcc > /dev/null; }

# Runs <command> with the NAME=value pairs given, and without the loader's names that the run inherits: a test runner
# can set BASH_ENV (test-changed.sh sets its hook there), and a shell that has loaded the builtins sets the other two.
shaccel_env() { env -u BASH_ENV -u CONVEYOR_SH_ACCEL_SO -u CONVEYOR_SH_ACCEL_NEXT "$@"; } # [NAME=value ...] <command> [args]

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
  # A child of another bash: the build CONVEYOR_SH_ACCEL_SO names is that bash's, so this one loads its own.
  mkdir -p "$d/other" && cp "$so" "$d/other/builtins-$HOSTTYPE-bash3.2-0000000000000000.so" || fail "the fixture could not be made"
  out=$(shaccel_env CONVEYOR_SH_ACCEL_SO=$d/other/builtins-$HOSTTYPE-bash3.2-0000000000000000.so XDG_CACHE_HOME=$d/c bash -c '. "$1"; echo "rc=$? so=$CONVEYOR_SH_ACCEL_SO"' _ "$L" 2>&1)
  [ "$out" = "rc=0 so=$so" ] || fail "sourced with CONVEYOR_SH_ACCEL_SO naming a bash 3.2 build, load.sh did not load this bash's own build $so: $out"
}

# Bug caught: two shells that start at once with no build in the cache both compile it (test cases side by side share
# one cache). What must stay true: one gcc run for each build. The other writer is a second load.sh: it is held just
# past its check that the build is not there (its mkdir of the cache folder) while the first is held in gcc, and only
# then is the first let go. FIFOs are the barriers; a step that never comes ends at the file's timeout.
t_shaccelonce() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh a b ra rb
  mkdir -p "$d/bin" && mkfifo "$d/mk" "$d/started" "$d/go" \
    && printf '#!/bin/sh\necho mkdir > "%s"; exec %s "$@"\n' "$d/mk" "$(command -v mkdir)" > "$d/bin/mkdir" \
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
# returns 0, or hangs, when the daemon is not there or ends with no exit code or sends a frame it does not know.
t_shaccelrpc() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh pid out hold; mkdir -p "$d" || fail "the fixture could not be made"
  shaccel_daemon "$d/daemon.py" && mkfifo "$d/ready" "$d/never" || fail "the fixture could not be made"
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
    stdb_rpc "$2/none" "$2/f" 0 < /dev/null; echo "nosock=$?"' _ "$L" "$d" > "$d/res" 2>&1
  hold=$?; kill "$pid"; wait "$pid" 2> /dev/null
  [ "$hold" = 0 ] || fail "the shell that ran stdb_rpc exited $hold: $(cat "$d/res")"
  grep -qx 'big=7' "$d/res" && cmp -s "$d/want" "$d/out" && cmp -s "$d/want.err" "$d/err" \
    || fail "stdb_rpc with 300000 bytes of stdin and args 7, 'a b', '': not the daemon's stdout, stderr and exit 7: $(head -c 300 "$d/res"); stderr: $(head -c 300 "$d/err" | od -c | head -3); cmp: $(cmp "$d/want" "$d/out" 2>&1)"
  grep -qx 'empty=0' "$d/res" && cmp -s "$d/want0" "$d/out0" && cmp -s "$d/want0.err" "$d/err0" || fail "stdb_rpc with an empty stdin and arg 0: not the daemon's answer: $(cat "$d/res"); stdout: $(cat "$d/out0"); stderr: $(cat "$d/err0")"
  grep -qx 'max=255' "$d/res" || fail "stdb_rpc with arg 255 did not return 255: $(cat "$d/res")"
  grep -qx 'early' "$d/res" && grep -qx 'early=3' "$d/res" || fail "stdb_rpc with arg early and a stdin that never ends did not return the daemon's 3: $(cat "$d/res")"
  grep -q 'closed the connection before its exit code' "$d/res" && grep -qx 'noexit=1' "$d/res" || fail "stdb_rpc with a daemon that ends with no exit code did not fail with 1: $(cat "$d/res")"
  grep -q 'unknown type 0x5a' "$d/res" && grep -qx 'badtype=1' "$d/res" || fail "stdb_rpc with a daemon frame of type Z did not fail with 1: $(cat "$d/res")"
  grep -q "could not connect to $d/none" "$d/res" && grep -qx 'nosock=1' "$d/res" || fail "stdb_rpc with no socket at $d/none did not fail with 1: $(cat "$d/res")"
}
