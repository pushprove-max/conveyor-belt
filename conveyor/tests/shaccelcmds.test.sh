#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the flock, rm, cat, mkdir, stat, mv, head, tail, wc and cksum builtins in tools/sh-accel/conveyor_builtins.c.
# Linux only, with gcc; elsewhere each case returns 0 via shaccel_host.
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
        for c in flock rm cat mkdir stat mv head tail wc cksum; do [ "$(type -t "$c")" = builtin ] || exit 96; done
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

# Builds an LD_PRELOAD helper that blocks fork() when SHACCEL_NO_FORK=1, so delegation fails even as root.
shaccel_build_nofork() { # <out.so>
  gcc -shared -fPIC -o "$1" -x c - -ldl <<'C' || fail "cannot build nofork preload helper"
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <stdlib.h>
#include <unistd.h>
static int nofork(void) { const char *v = getenv("SHACCEL_NO_FORK"); return v && v[0] == '1' && v[1] == '\0'; }
pid_t fork(void) {
  static pid_t (*real)(void);
  if (nofork()) { errno = EPERM; return -1; }
  if (!real) real = dlsym(RTLD_NEXT, "fork");
  return real ? real() : (errno = ENOSYS, -1);
}
C
}

# Bugs caught: stdout, stderr or exit code of stat, mv, head, tail, wc or cksum differs from the system program for any
# supported flag, missing file, empty file, edge case, or unsupported flag (which must delegate to PATH).
t_shaccelcmds2cmp() {
  shaccel_host || return 0
  # Compare stat builtin directly against /usr/bin/stat on the same files so %Y, %Z and %i match identically.
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh out sbin
  sbin=$(type -P stat) || fail "cannot find system stat"
  mkdir -p "$d/stat" && printf 'hello\n' > "$d/stat/f" && : > "$d/stat/empty" \
    && ln -s f "$d/stat/sym" && ln -s nope "$d/stat/dsym" || fail "cannot create stat fixture"
  out=$(shaccel_env PATH=/usr/bin:/bin:$PATH XDG_CACHE_HOME="$T/shaccel-cache" bash -c '
    set +e
    . "$1" --test-cmds || exit 98
    [ "$(type -t stat)" = builtin ] || exit 96
    cd "$2" || exit 97
    sys=$3
    cmp_stat() {
      (enable -d stat && stat "$@") > ../s.out 2> ../s.err; src=$?
      stat "$@" > ../b.out 2> ../b.err; brc=$?
      [ "$src" = "$brc" ] && cmp -s ../s.out ../b.out && cmp -s ../s.err ../b.err \
        || { echo "mismatch for $* (rc sys=$src blt=$brc): sys=$(cat ../s.out ../s.err) blt=$(cat ../b.out ../b.err)"; exit 1; }
    }
    LC_ALL=C cmp_stat -c "%s %Y %Z %i %d %u %g %a %n" -- f empty sym dsym
    LC_ALL=C cmp_stat -c "%.9Y %.9Z" -- f
    cmp_stat -L -c "%a %u %s" -- sym
    cmp_stat -c"%s %n" f
    cmp_stat -L -c "%s" -- dsym
    cmp_stat -c "%s" -- missing
    cmp_stat -c "%s" f missing
    cmp_stat -t f
    cmp_stat -c "%x" f
    cmp_stat f
    cmp_stat -c "%s"
    "$sys" -c "%d %i %n" -- - < f > ../s.out 2> ../s.err; src=$?
    stat -c "%d %i %n" -- - < f > ../b.out 2> ../b.err; brc=$?
    [ "$src" = "$brc" ] && cmp -s ../s.out ../b.out && cmp -s ../s.err ../b.err \
      || { echo "mismatch for stdin stat (rc sys=$src blt=$brc)"; exit 1; }
  ' _ "$L" "$d/stat" "$sbin" 2>&1) || fail "stat-basic: $out"
  shaccel_cmd_cmp "mv-basic" '
    printf "one\n" > a; : > empty; mkdir d target
    mv a b; echo "plain=$? a=$(test -e a && echo y || echo n) b=$(cat b)"
    mv -f b c; echo "f=$? c=$(cat c)"
    mv -f -- empty empty2; echo "empty=$? e2=$(test -e empty2 && echo y || echo n)"
    printf "dash\n" > ./-src; mv -f -- -src dashdst; echo "dd=$? v=$(cat dashdst)"
    ln -s target ldir; printf "rep\n" > rep
    mv -fT -- rep ldir; echo "fT=$? sym=$(test -L ldir && echo y || echo n) v=$(cat ldir)"
    printf "x\n" > x; printf "y\n" > y
    mv -n -- x y; echo "n_exists=$? x=$(cat x) y=$(cat y)"
    mv -n -- x d/; echo "n_dir=$? dx=$(cat d/x)"
    printf "m1\n" > m1; printf "m2\n" > m2
    mv -n -- m1 m2 d; echo "multi=$? d1=$(cat d/m1) d2=$(cat d/m2)"
    mv missing z; echo "miss=$?"
    mv -f d/x d/x; echo "same=$?"
    mv -v d/x d/x2; echo "unsup_v=$? x2=$(cat d/x2)"
    mv -fn d/x2 d/x3; echo "unsup_fn=$?"
  '
  shaccel_cmd_cmp "head-basic" '
    printf "l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\nl11\nl12\n" > f; : > empty; mkdir dir
    printf "a\nb\nc" > notrail; printf "dash\n" > ./-h
    head f; echo ":def=$?"
    head -n 2 f; echo ":n2=$?"
    head -n2 f; echo ":n2a=$?"
    head -n 0 f; echo ":n0=$?"
    head -n 0 dir; echo ":n0dir=$?"
    head -c 5 f; echo ":c5=$?"
    head -c0 f; echo ":c0=$?"
    head -c 4 empty; echo ":empty=$?"
    head -1 f; echo ":num=$?"
    head -n 1 -c 4 f; echo ":last=$?"
    head -- -h; echo ":dd=$?"
    { head -n 1; cat; } < notrail; echo ":seek=$?"
    head -n 2 missing; echo ":miss=$?"
    head -n 2 dir; echo ":dir=$?"
    head -n 1 f empty; echo ":multi=$?"
    head -n 2 -1 f; echo ":late_num=$?"
    head -1 -2 f; echo ":dbl_num=$?"
    head -c 3 -1 f; echo ":c_late_num=$?"
    head -1 -n 1 f; echo ":num_then_n=$?"
    head -q -n 1 f; echo ":unsup_q=$?"
    head -n +1 f; echo ":unsup_plus=$?"
    head -n 1k f; echo ":unsup_suf=$?"
  '
  # pipe: printf writes 6 bytes, well under one pipe buffer; keeps stdin non-seekable
  shaccel_cmd_cmp "head-pipe" 'printf "p1\np2\n" | head -n 1 -; echo ":pipe=$?"'
  shaccel_cmd_cmp "tail-basic" '
    printf "l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\nl11\nl12\n" > f; : > empty; mkdir dir
    printf "a\nb\nc" > notrail; printf "\n\n" > nl2; printf "dash\n" > ./-t
    tail f; echo ":def=$?"
    tail -n 2 f; echo ":n2=$?"
    tail -n2 f; echo ":n2a=$?"
    tail -n 0 f; echo ":n0=$?"
    tail -n 0 dir; echo ":n0dir=$?"
    tail -n +10 f; echo ":np10=$?"
    tail -n +0 f; echo ":np0=$?"
    tail -n +20 f; echo ":np20=$?"
    tail -c 4 f; echo ":c4=$?"
    tail -c0 f; echo ":c0=$?"
    tail -c +4 f; echo ":cp4=$?"
    tail -c +999 f; echo ":cp999=$?"
    tail -2 f; echo ":num=$?"
    tail -n 1 -c 3 f; echo ":last=$?"
    tail -n 2 notrail; echo ":notrail=$?"
    tail -n 1 nl2; echo ":nl2=$?"
    tail -n 2 empty; echo ":empty=$?"
    tail -c 2 empty; echo ":cempty=$?"
    tail -- -t; echo ":dd=$?"
    printf "p1\np2\np3\n" | tail -n 2 -; echo ":pipe_n=$?"
    printf "p1\np2\np3\n" | tail -n +2; echo ":pipe_np=$?"
    printf "abcdef" | tail -c 3; echo ":pipe_c=$?"
    printf "abcdef" | tail -c +3; echo ":pipe_cp=$?"
    tail -n 2 missing; echo ":miss=$?"
    tail -n 2 dir; echo ":dir=$?"
    tail -n 1 f empty; echo ":multi=$?"
    tail -n 2 -1 f; echo ":late_num=$?"
    tail -1 -2 f; echo ":dbl_num=$?"
    tail -c 3 -1 f; echo ":c_late_num=$?"
    tail -1 -n 1 f; echo ":num_then_n=$?"
    tail -q -n 1 f; echo ":unsup_q=$?"
    tail -n -1 f; echo ":unsup_neg=$?"
    tail -c 1k f; echo ":unsup_suf=$?"
  '
  shaccel_cmd_cmp "wc-basic" '
    printf "a\nb\nc" > f; printf "0123456789\n" > f11; : > empty; mkdir dir; printf "dash\n" > ./-w
    wc -l < f; echo "ls=$?"
    wc -c < f; echo "cs=$?"
    wc -lc < f; echo "lcs=$?"
    wc -l f; echo "lf=$?"
    wc -c f; echo "cf=$?"
    wc -l -c f; echo "lcf=$?"
    wc -lc f11; echo "lc11=$?"
    wc -lc < f11; echo "lc11s=$?"
    printf "a\nb\n" | wc -lc; echo "lcpipe=$?"
    printf "a\nb\n" | wc -lc -; echo "lcpipe_d=$?"
    wc -lc empty; echo "lcempty=$?"
    wc -lc /dev/null; echo "lcdevnull=$?"
    printf "x\n" | wc -l; echo "lpipe=$?"
    printf "x\n" | wc -c; echo "cpipe=$?"
    wc -l empty; echo "le=$?"
    wc -c empty; echo "ce=$?"
    wc -l -- -w; echo "dd=$?"
    printf "x\ny\n" | wc -l -; echo "dash=$?"
    wc -l missing; echo "miss=$?"
    wc -l dir; echo "dir=$?"
    wc -l f empty; echo "multi=$?"
    wc -w f; echo "unsup_w=$?"
    wc f; echo "unsup_noflag=$?"
  '
  shaccel_cmd_cmp "cksum-basic" '
    printf "abc\ndef" > f; : > empty; mkdir dir; printf "dash\n" > ./-k
    cksum < f; echo "s=$?"
    cksum f; echo "f=$?"
    cksum empty; echo "e=$?"
    cksum f empty; echo "multi=$?"
    cksum -- -k; echo "dd=$?"
    printf "hi\n" | cksum -; echo "dash=$?"
    cksum missing; echo "miss=$?"
    cksum dir; echo "dir=$?"
    cksum -a crc f; echo "unsup=$?"
  '
  # Supported calls on regular files must run in-process with no fork (under ulimit -u 1, delegation fails to fork).
  mkdir -p "$d/nf2" && printf 'one\ntwo\n' > "$d/nf2/f" || fail "cannot create nofork fixture"
  out=$(shaccel_env PATH=/usr/bin:/bin:$PATH XDG_CACHE_HOME="$T/shaccel-cache" bash -c '
    . "$1" --test-cmds || exit 98
    cd "$2" || exit 97
    ulimit -u 1 || exit 95
    stat -c "%s" f && head -n 1 f && tail -n 1 f && wc -l f && cksum f && mv -f f g && test -f g
  ' _ "$L" "$d/nf2" 2>&1) || fail "six new builtins failed under ulimit -u 1: $out"
  [[ $out == *"8"* && $out == *"one"* && $out == *"two"* && $out == *"2 f"* ]] \
    || fail "unexpected output under ulimit -u 1: $out"
}

# Bugs caught: a builtin runs in place of a stub placed earlier on PATH (per-command PATH=... or exported PATH), or
# drops the call's own env variables, args or exit code.
t_shaccelcmdsstub() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh c out want="" cmds="flock rm cat mkdir stat mv head tail wc cksum"
  mkdir -p "$d/stub" || fail "cannot create stub dir"
  for c in $cmds; do
    # stub: records that a stub earlier on PATH ran in place of the builtin, with FOO and args
    printf '#!/bin/sh\necho "stub-%s FOO=$FOO $*"; exit 42\n' "$c" > "$d/stub/$c" \
      && chmod +x "$d/stub/$c" || fail "cannot create $c stub"
  done
  out=$(shaccel_env PATH=/usr/bin:/bin:$PATH XDG_CACHE_HOME="$T/shaccel-cache" bash -c '
    . "$1" --test-cmds || exit 98
    for c in flock rm cat mkdir stat mv head tail wc cksum; do [ "$(type -t "$c")" = builtin ] || exit 96; done
    i=0
    for c in flock rm cat mkdir stat mv head tail wc cksum; do
      i=$((i + 1)); FOO=$i PATH=$2:$PATH "$c" arg; echo "rc=$?"
    done
    export PATH=$2:$PATH
    for c in flock rm cat mkdir stat mv head tail wc cksum; do
      "$c" arg2; echo "rc=$?"
    done
  ' _ "$L" "$d/stub" 2>&1)
  local i=0
  for c in $cmds; do i=$((i + 1)); want+="stub-$c FOO=$i arg"$'\nrc=42\n'; done
  for c in $cmds; do want+="stub-$c FOO= arg2"$'\nrc=42\n'; done
  want=${want%$'\n'}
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

# Bug caught: cat, stat, head, tail, wc or cksum builtin bypasses libc open()/lstat() so LD_PRELOAD libconveyor_deps.so
# stops recording files read or probed by the engine, or delegates to the system program (which still passes under
# ulimit -u 1 when running as root).
t_shaccelcmdscattrace() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh so m out c
  mkdir -p "$d/root" || fail "cannot create trace root"
  so=$(HERE=$SRC CODE='' XDG_CACHE_HOME="$T/shaccel-cache" bash -c '. "$1/lib/portable.sh" && . "$1/lib/testcache.sh" && cachedeps' _ "$SRC") \
    || fail "cannot build libconveyor_deps.so via cachedeps"
  shaccel_build_nofork "$d/nofork.so"
  for c in cat stat head tail wc cksum; do
    printf 'hello\n' > "$d/root/r-$c.txt" || fail "cannot create read fixture for $c"
    m=$d/m-$c
    out=$(shaccel_env PATH=/usr/bin:/bin:$PATH XDG_CACHE_HOME="$T/shaccel-cache" \
      LD_PRELOAD="$d/nofork.so:$so" CONVEYOR_DEPS_ROOT="$d/root" CONVEYOR_DEPS_OUT="$m" \
      bash -c '
        . "$1" --test-cmds || exit 98
        cmd=$3
        [ "$(type -t "$cmd")" = builtin ] || exit 96
        cd "$2" || exit 97
        export SHACCEL_NO_FORK=1
        case $cmd in
          cat) cat "r-$cmd.txt" || exit 94; cat "m-$cmd.txt" 2>/dev/null || : ;;
          stat) stat -c "%s" "r-$cmd.txt" || exit 94; stat -c "%s" "m-$cmd.txt" 2>/dev/null || : ;;
          head) head -n 1 "r-$cmd.txt" || exit 94; head -n 1 "m-$cmd.txt" 2>/dev/null || : ;;
          tail) tail -n 1 "r-$cmd.txt" || exit 94; tail -n 1 "m-$cmd.txt" 2>/dev/null || : ;;
          wc) wc -l "r-$cmd.txt" || exit 94; wc -l "m-$cmd.txt" 2>/dev/null || : ;;
          cksum) cksum "r-$cmd.txt" || exit 94; cksum "m-$cmd.txt" 2>/dev/null || : ;;
        esac
      ' _ "$L" "$d/root" "$c" 2>&1) || fail "$c builtin under tracer failed (rc=$?): $out"
    grep -qx "F r-$c.txt" "$m" && grep -qx "M m-$c.txt" "$m" \
      || fail "read-manifest tracer missed $c builtin reads (manifest: $(cat "$m" 2>&1))"
  done
}

# Bug caught: load.sh --startup enables or leaves enabled stat, mv, head, tail, wc or cksum in live loops when
# CONVEYOR_SH_ACCEL_CMDS=1 or those builtins are inherited from an outer test shell.
t_shaccelcmdsstartup() {
  shaccel_host || return 0
  local L=$SRC/tools/sh-accel/load.sh
  shaccel_env PATH=/usr/bin:/bin:$PATH XDG_CACHE_HOME="$T/shaccel-cache" bash -c '
    . "$1" --startup || exit 1
    for c in stat mv head tail wc cksum; do [ "$(type -t "$c")" != builtin ] || exit 2; done
    CONVEYOR_SH_ACCEL_CMDS=1 bash -c ". \"\$1\" --startup || exit 3
      [ -z \"\${CONVEYOR_SH_ACCEL_CMDS+x}\" ] || exit 4
      for c in stat mv head tail wc cksum; do [ \"\$(type -t \"\$c\")\" != builtin ] || exit 5; done" _ "$1" || exit $?
    . "$1" --test-cmds || exit 6
    for c in stat mv head tail wc cksum; do [ "$(type -t "$c")" = builtin ] || exit 7; done
    . "$1" --startup --test-cmds || exit 8
    [ "${CONVEYOR_SH_ACCEL_CMDS:-}" = 1 ] || exit 9
    for c in stat mv head tail wc cksum; do [ "$(type -t "$c")" = builtin ] || exit 10; done
    . "$1" --startup || exit 11
    [ -z "${CONVEYOR_SH_ACCEL_CMDS+x}" ] || exit 12
    for c in stat mv head tail wc cksum; do [ "$(type -t "$c")" != builtin ] || exit 13; done
  ' _ "$L" || fail "load.sh --startup did not keep the six new builtins off (step $?)"
}
