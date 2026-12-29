#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the flock, rm, cat and mkdir builtins in tools/sh-accel/conveyor_builtins.c. Linux only, with gcc;
# elsewhere each case returns 0 via shaccel_host.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/shaccel.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revivecase.sh"

# Runs a snippet twice (once with the system tools, once with sh-accel loaded) in separate clean subdirectories and
# compares stdout, stderr and exit code.
shaccel_cmd_cmp() { # <label> <script>
  local label=$1 script=$2 d=$T/$CASE L=$SRC/tools/sh-accel/load.sh p rc r_rc b_rc
  for p in sys blt; do
    mkdir -p "$d/$p/work" || fail "cannot create fixture dir for $label ($p)"
    shaccel_env PATH=/usr/bin:/bin:$PATH XDG_CACHE_HOME="$T/shaccel-cache" bash -c '
      set +e
      mode=$1; loader=$2; work=$3; script=$4
      cd "$work" || exit 97
      if [ "$mode" = blt ]; then
        . "$loader" --test-cmds || exit 98
        for c in flock rm cat mkdir; do [ "$(type -t "$c")" = builtin ] || exit 96; done
      fi
      eval "$script"
    ' _ "$p" "$L" "$d/$p/work" "$script" > "$d/$p.out" 2> "$d/$p.err"
    rc=$?
    if [ "$p" = sys ]; then r_rc=$rc; else b_rc=$rc; fi
  done
  [ "$r_rc" = "$b_rc" ] \
    && cmp -s "$d/sys.out" "$d/blt.out" \
    && cmp -s "$d/sys.err" "$d/blt.err" \
    || fail "$label: builtin differed from system (rc sys=$r_rc blt=$b_rc); out sys=$(head -c 200 "$d/sys.out") blt=$(head -c 200 "$d/blt.out"); err sys=$(head -c 200 "$d/sys.err") blt=$(head -c 200 "$d/blt.err")"
}

# Bugs caught: stdout, stderr or exit code of flock, rm, cat or mkdir differs from the system program for any supported
# flag, operand shape, delegated flag or error case (bad fd, missing file, dir without -r, trailing slash, input==output,
# mode bits with -m and -p -m, special rm operands).
t_shaccelcmdscmp() {
  shaccel_host || return 0
  # flock: -x, -s, -u, -n, -w 0, -ns, -nx, --, EBADF, and delegated -E/-o
  shaccel_cmd_cmp "flock-basic" '
    : > lk
    exec 9>>lk
    flock 9; echo "ex=$?"
    flock -x 9; echo "x=$?"
    flock -s 9; echo "s=$?"
    flock -n 9; echo "n=$?"
    flock -ns 9; echo "ns=$?"
    flock -nx 9; echo "nx=$?"
    flock -u 9; echo "u=$?"
    flock -w 0 9; echo "w0=$?"
    flock -- 9; echo "dd=$?"
    exec 9>&-
  '
  shaccel_cmd_cmp "flock-badfd" 'flock 99; echo "rc=$?"; flock -n 99; echo "nrc=$?"; flock -u 99; echo "urc=$?"'
  shaccel_cmd_cmp "flock-delegated" '
    : > lk
    exec 9>>lk
    flock -E 42 -n 9; echo "e=$?"
    exec 9>&-
    flock lk true; echo "file=$?"
  '
  # cat: no args (stdin), -, multi-file, --, binary/NUL, missing file, directory, input==output, delegated -n
  shaccel_cmd_cmp "cat-basic" '
    printf "a\nb\n" > f1
    printf "c\x00d" > f2
    cat f1 f2; echo ":rc=$?"
    printf "in\n" | cat; echo ":stdin=$?"
    printf "mid\n" | cat f1 - f2; echo ":dash=$?"
    printf "dashfile\n" > ./-dash
    cat -- -dash; echo ":dd=$?"
  '
  shaccel_cmd_cmp "cat-errors" '
    mkdir d
    cat nofile; echo "miss=$?"
    cat d; echo "dir=$?"
    printf "keep\n" > same
    cat same > same; echo "same=$?"
    cat -n same; echo "flag=$?"
  '
  # rm: -f, -r, -R, -rf, -r -f, --, 0 args with/without -f, missing, symlink to dir, special operands, dir without -r
  shaccel_cmd_cmp "rm-basic" '
    : > a; : > b; : > ./-weird
    rm a; echo "plain=$? e=$( [ -e a ] && echo y || echo n )"
    rm -f b missing; echo "f=$? e=$( [ -e b ] && echo y || echo n )"
    rm -f; echo "f0=$?"
    rm -f ""; echo "fempty=$?"
    rm -f -- -weird; echo "dd=$? e=$( [ -e -weird ] && echo y || echo n )"
    mkdir -p tree/sub target; : > tree/f1; : > tree/sub/f2; : > target/keep
    ln -s ../target tree/link
    [ -e tree/link/keep ] || exit 94
    rm -rf tree; echo "rf=$? te=$( [ -e tree ] && echo y || echo n ) ke=$( [ -e target/keep ] && echo y || echo n )"
    mkdir -p t2/s; : > t2/s/x
    rm -R t2; echo "R=$? e=$( [ -e t2 ] && echo y || echo n )"
    mkdir -p t3/s; : > t3/s/x
    rm -r -f -- t3; echo "r_f=$? e=$( [ -e t3 ] && echo y || echo n )"
    rm -rf missingdir; echo "rfmiss=$?"
  '
  shaccel_cmd_cmp "rm-errors" '
    mkdir d
    rm; echo "noarg=$?"
    rm nofile; echo "miss=$?"
    rm d; echo "dir=$?"
    rm -f d; echo "fdir=$?"
    rm -rf .; echo "dot=$?"
    mkdir -p f; : > f/x
    rm -f f/x/child; echo "enotdir=$?"
  '
  # mkdir: plain, -p, -m 700, -p -m 700, --, existing, file conflict, missing parent, delegated -v
  shaccel_cmd_cmp "mkdir-basic" '
    umask 0022
    mkdir d1; echo "d1=$? $(stat -c %a d1)"
    mkdir -p a/b/c; echo "p=$? $(stat -c %a a/b/c)"
    mkdir -p a/b/c; echo "p2=$?"
    mkdir -m 700 m1; echo "m1=$? $(stat -c %a m1)"
    mkdir -m750 m2; echo "m2=$? $(stat -c %a m2)"
    mkdir -p -m 700 p1/sub; echo "pm=$? $(stat -c %a p1) $(stat -c %a p1/sub)"
    mkdir -p -m 700 p1/sub2; echo "pm_exist=$? $(stat -c %a p1) $(stat -c %a p1/sub2)"
    mkdir -- -dash; echo "dd=$? $( [ -d ./-dash ] && echo y || echo n )"
    echo "umask=$(umask)"
  '
  shaccel_cmd_cmp "mkdir-errors" '
    mkdir d; : > f
    mkdir; echo "noarg=$?"
    mkdir d; echo "exist=$?"
    mkdir f; echo "file=$?"
    mkdir -p f; echo "pfile=$?"
    mkdir -p f/child; echo "pfchild=$?"
    mkdir no/parent; echo "nop=$?"
    mkdir -m u=rwx sym; echo "sym=$? $( [ -d sym ] && echo y || echo n )"
    mkdir -v verb; echo "verb=$? $( [ -d verb ] && echo y || echo n )"
  '
  # Verify simple supported calls run in-process with no fork (under ulimit -u 1, a delegated call fails to fork).
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh out
  mkdir -p "$d/nf" && printf 'hi\n' > "$d/nf/f" && : > "$d/nf/lk" || fail "cannot create nofork fixture"
  out=$(shaccel_env PATH=/usr/bin:/bin:$PATH XDG_CACHE_HOME="$T/shaccel-cache" bash -c '
    . "$1" --test-cmds || exit 98
    cd "$2" || exit 97
    exec 9>>lk
    ulimit -u 1 || exit 95
    mkdir -p a/b && cat f && flock -x 9 && flock -u 9 && rm -rf a f
  ' _ "$L" "$d/nf" 2>&1) || fail "supported builtins failed under ulimit -u 1: $out"
  [ "$out" = hi ] || fail "cat under ulimit -u 1 printed wrong output: $out"
}

# Bugs caught: a builtin runs in place of a stub placed earlier on PATH (per-command PATH=... or exported PATH), or
# drops the call's own env variables, args or exit code.
t_shaccelcmdsstub() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh c out want
  mkdir -p "$d/stub" || fail "cannot create stub dir"
  for c in flock rm cat mkdir; do
    # stub: records that a stub earlier on PATH ran in place of the builtin, with FOO and args
    printf '#!/bin/sh\necho "stub-%s FOO=$FOO $*"; exit 42\n' "$c" > "$d/stub/$c" \
      && chmod +x "$d/stub/$c" || fail "cannot create $c stub"
  done
  out=$(shaccel_env PATH=/usr/bin:/bin:$PATH XDG_CACHE_HOME="$T/shaccel-cache" bash -c '
    . "$1" --test-cmds || exit 98
    for c in flock rm cat mkdir; do [ "$(type -t "$c")" = builtin ] || exit 96; done
    FOO=1 PATH=$2:$PATH flock -n 9; echo "rc=$?"
    FOO=2 PATH=$2:$PATH rm -f nope; echo "rc=$?"
    FOO=3 PATH=$2:$PATH cat nope; echo "rc=$?"
    FOO=4 PATH=$2:$PATH mkdir -p x; echo "rc=$?"
    export PATH=$2:$PATH
    flock 9; echo "rc=$?"
    rm -rf y; echo "rc=$?"
    cat z; echo "rc=$?"
    mkdir w; echo "rc=$?"
  ' _ "$L" "$d/stub" 2>&1)
  want='stub-flock FOO=1 -n 9
rc=42
stub-rm FOO=2 -f nope
rc=42
stub-cat FOO=3 nope
rc=42
stub-mkdir FOO=4 -p x
rc=42
stub-flock FOO= 9
rc=42
stub-rm FOO= -rf y
rc=42
stub-cat FOO= z
rc=42
stub-mkdir FOO= w
rc=42'
  [ "$out" = "$want" ] || fail "stubs earlier on PATH did not run in place of builtins: got: $out"
}

# Bugs caught: flock -w hangs or returns the wrong exit code when a lock is held; SIGTERM fails to end a waiting
# flock (both default disposition and a bash trap with SA_RESTART).
t_shaccelcmdsflockwait() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh lk holdfd out rc
  mkdir -p "$d" && lk=$d/lock && : > "$lk" || fail "cannot create lock fixture"
  exec {holdfd}>>"$lk" && flock -xn "$holdfd" || { exec {holdfd}>&-; fail "cannot hold lock"; }
  # 1) Timeout returns 1 promptly (well under 3 s for -w 0.2).
  out=$(shaccel_env PATH=/usr/bin:/bin:$PATH XDG_CACHE_HOME="$T/shaccel-cache" bash -c '
    . "$1" --test-cmds || exit 98
    [ "$(type -t flock)" = builtin ] || exit 96
    exec 9>>"$2"
    t0=${EPOCHREALTIME/[.,]/}
    flock -w 0.2 9; rc=$?
    t1=${EPOCHREALTIME/[.,]/}
    dt=$(( (t1 - t0) / 1000 ))
    echo "rc=$rc dt=$dt"
  ' _ "$L" "$lk" 2>&1)
  [[ $out =~ ^rc=1\ dt=([0-9]+)$ ]] && [ "${BASH_REMATCH[1]}" -ge 150 ] && [ "${BASH_REMATCH[1]}" -lt 3000 ] \
    || { exec {holdfd}>&-; fail "flock -w 0.2 did not exit 1 on time: $out"; }
  # 2) TERM ends a blocking flock wait (default SIG_DFL -> exit 143).
  local p wp
  mkfifo "$d/ready" || fail "cannot create ready fifo"
  shaccel_env PATH=/usr/bin:/bin:$PATH XDG_CACHE_HOME="$T/shaccel-cache" bash -c '
    . "$1" --test-cmds || exit 98
    [ "$(type -t flock)" = builtin ] || exit 96
    exec 9>>"$3"
    echo "$$" > "$2/ready"
    flock 9
  ' _ "$L" "$d" "$lk" & p=$!
  read -r wp < "$d/ready"
  wait_until "rv_lockwaits $wp" || { kill -TERM "$wp" 2>/dev/null; wait "$p" 2>/dev/null; exec {holdfd}>&-; fail "flock never entered kernel wait"; }
  kill -TERM "$wp"
  wait "$p"; rc=$?
  [ "$rc" = 143 ] || { exec {holdfd}>&-; fail "SIGTERM did not end blocking flock wait with 143: $rc"; }
  # 3) TERM ends a trapped flock -w 10 wait immediately instead of restarting under SA_RESTART.
  mkfifo "$d/ready2" || { exec {holdfd}>&-; fail "cannot create ready2 fifo"; }
  shaccel_env PATH=/usr/bin:/bin:$PATH XDG_CACHE_HOME="$T/shaccel-cache" bash -c '
    . "$1" --test-cmds || exit 98
    [ "$(type -t flock)" = builtin ] || exit 96
    trap "echo trapped" TERM
    exec 9>>"$3"
    echo "$$" > "$2/ready2"
    flock -w 10 9
    echo "after=$?"
  ' _ "$L" "$d" "$lk" > "$d/trap.out" 2>&1 & p=$!
  read -r wp < "$d/ready2"
  wait_until "rv_lockwaits $wp" || { kill -TERM "$wp" 2>/dev/null; wait "$p" 2>/dev/null; exec {holdfd}>&-; fail "trapped flock never entered kernel wait"; }
  kill -TERM "$wp"
  wait "$p"; rc=$?
  exec {holdfd}>&-
  out=$(cat "$d/trap.out")
  [ "$rc" = 0 ] && [[ $out == *trapped* ]] && [[ $out == *"after=143"* ]] \
    || fail "SIGTERM did not interrupt trapped flock -w 10 wait promptly (rc=$rc): $out"
}

# Bug caught: the cat builtin bypasses libc open() (e.g. via raw syscall) so LD_PRELOAD libconveyor_deps.so stops
# recording files that the engine reads with cat, or delegates read.txt/missing.txt to the system cat (which still
# prints hello and writes both manifest entries when running as root because ulimit -u 1 does not limit root).
t_shaccelcmdscattrace() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh so m out
  mkdir -p "$d/root" || fail "cannot create trace root"
  printf 'hello\n' > "$d/root/read.txt" || fail "cannot create read fixture"
  m=$d/manifest
  so=$(HERE=$SRC CODE='' XDG_CACHE_HOME="$T/shaccel-cache" bash -c '. "$1/lib/portable.sh" && . "$1/lib/testcache.sh" && cachedeps' _ "$SRC") \
    || fail "cannot build libconveyor_deps.so via cachedeps"
  # Block fork in userspace via LD_PRELOAD so delegation fails even as root (ulimit -u 1 does not apply to uid 0).
  gcc -shared -fPIC -o "$d/nofork.so" -x c - -ldl <<'C' || fail "cannot build nofork preload helper"
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <stdlib.h>
#include <unistd.h>

static int nofork(void) {
  const char *v = getenv("SHACCEL_NO_FORK");
  return v && v[0] == '1' && v[1] == '\0';
}

pid_t fork(void) {
  static pid_t (*real)(void);
  if (nofork()) { errno = EPERM; return -1; }
  if (!real) real = dlsym(RTLD_NEXT, "fork");
  return real ? real() : (errno = ENOSYS, -1);
}
C
  out=$(shaccel_env PATH=/usr/bin:/bin:$PATH XDG_CACHE_HOME="$T/shaccel-cache" \
    LD_PRELOAD="$d/nofork.so:$so" CONVEYOR_DEPS_ROOT="$d/root" CONVEYOR_DEPS_OUT="$m" \
    bash -c '
      . "$1" --test-cmds || exit 98
      [ "$(type -t cat)" = builtin ] || exit 96
      cd "$2" || exit 97
      export SHACCEL_NO_FORK=1
      cat read.txt || exit 94
      cat missing.txt 2>/dev/null || :
    ' _ "$L" "$d/root" 2>&1) || fail "cat builtin under tracer failed (rc=$?): $out"
  [ "$out" = "hello" ] || fail "cat builtin under tracer printed wrong output: $out"
  grep -qx 'F read.txt' "$m" && grep -qx 'M missing.txt' "$m" \
    || fail "read-manifest tracer missed cat builtin reads (manifest: $(cat "$m" 2>&1))"
}
