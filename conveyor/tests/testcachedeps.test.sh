#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the read-manifest tracer of the test results cache (tools/libconveyor_deps.c, built by testcache.sh
# cachedeps()). Its F, M, D and X lines are what a later cache hashes to keep a test off, so a missed or a wrong line
# keeps a test off that should run. Kept apart from testcache.test.sh, which is at its size limit.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# depsbuild <cache folder> [<lib folder>]: cachedeps() of the engine's testcache.sh (or the copy in <lib folder>), its
# library under <cache folder>.
depsbuild() { XDG_CACHE_HOME=$1 bash -c '. "$1/lib/portable.sh" && . "$2/testcache.sh" && cachedeps' _ "$SRC" "${2:-$SRC/lib}"; }

# Bugs it catches: a read, run or listing in the repository not recorded (so a later cache would keep off a test whose
# input changed), a missing path not recorded as M (so a file made there later would not run it), a read outside the
# repository and the allowed folders not marked X (so an impure test would be kept), and lines that must not be
# there: $TMPDIR, .git/objects, a write-only open, the allowed folders, a folder only looked at. The script runs from a
# folder under the root, so each path is the repository's relative one, and ends in an exec of a script that runs.
# $TMPDIR is in the root and outside /tmp, so only its own rule keeps tmp/s out. Links: a link to a folder that is
# read (readlink) or looked at (lstat) is F lnd, not dropped as a folder; a file read only through a link (ln.txt to
# b.txt, lnd/one.txt to lst/one.txt) is F for the link's path and for the file it leads to.
t_depstrace() {
  local d=$T/$CASE so got want
  [ "$(uname -s)" = Linux ] && command -v gcc > /dev/null || return 0 # the tracer is Linux and gcc only: t_depsnone checks the rest
  mkdir -p "$d/r/lst" "$d/r/.git/objects/ab" "$d/r/tmp" || fail "the folders"
  so=$(depsbuild "$T/depscache") || fail "the tracer did not build: $so"
  echo a > "$d/r/a.txt"; echo b > "$d/r/b.txt"; echo one > "$d/r/lst/one.txt"; echo o > "$d/r/.git/objects/ab/cd"
  ln -s b.txt "$d/r/ln.txt" && ln -s lst "$d/r/lnd" || fail "the links"
  printf '%s\n' 'cd "$CONVEYOR_DEPS_ROOT" || exit 1; read -r x < a.txt; read -r x < ln.txt; [ -e none.txt ]; [ -r nor.txt ]; [ -e a.txt/x ]; : lst/*' \
    'readlink lnd > /dev/null; [ -L lnd ]; read -r x < lnd/one.txt' \
    'read -r x < .git/objects/ab/cd; : .git/objects/*; echo w > made.txt; echo s > "$TMPDIR/s"; read -r x < "$TMPDIR/s"' \
    'read -r x < /conveyor-deps-none; read -r x < /usr/conveyor-deps-none; read -r x < /tmp/conveyor-deps-none' \
    'read -r x < /etc/ld.so.conveyor-deps-none; exec ./sub.sh' > "$d/r/t.sh" || fail "the script"
  printf '#!/bin/sh\n[ -e gone.txt ]\n' > "$d/r/sub.sh" && chmod +x "$d/r/sub.sh" || fail "the script it runs"
  (cd "$d/r/lst" && env -i PATH=/usr/bin:/bin TMPDIR="$d/r/tmp" CONVEYOR_DEPS_ROOT="$d/r" CONVEYOR_DEPS_OUT="$d/out" \
    LD_PRELOAD="$so" bash ../t.sh 2>/dev/null)
  got=$(sort -u "$d/out" 2>/dev/null | tr '\n' '|')
  want='D lst|F a.txt|F b.txt|F ln.txt|F lnd|F lnd/one.txt|F lst/one.txt|F sub.sh|F t.sh|M a.txt/x|M gone.txt|M none.txt|M nor.txt|X /conveyor-deps-none|'
  [ "$got" = "$want" ] || fail "the lines of $d/r/t.sh run under the tracer: want '$want', got '$got'"
  # Each link check alone, as the run above has both and sort -u keeps one `F lnd`. Bug it catches: either one (a
  # readlink, an lstat) stopped recording the link to a folder, and the other's line hid it.
  local c
  for c in 'readlink lnd > /dev/null' '[ -L lnd ]'; do
    printf 'cd "$CONVEYOR_DEPS_ROOT" || exit 1; %s\n' "$c" > "$d/r/one.sh" && rm -f "$d/one.out" || fail "the script of $c"
    (cd "$d/r/lst" && env -i PATH=/usr/bin:/bin TMPDIR="$d/r/tmp" CONVEYOR_DEPS_ROOT="$d/r" CONVEYOR_DEPS_OUT="$d/one.out" \
      LD_PRELOAD="$so" bash ../one.sh 2>/dev/null)
    grep -qx 'F lnd' "$d/one.out" 2>/dev/null || fail "'$c' alone under the tracer did not record F lnd: $(cat "$d/one.out" 2>&1)"
  done
}

# Bugs it catches: the library built on each run (a test run pays the compile every time), or kept after its source
# changed (a run would load the old tracer). Its name holds the machine's arch and the start of the source's sha256.
t_depsbuild() {
  local d=$T/$CASE so again new sha
  [ "$(uname -s)" = Linux ] && command -v gcc > /dev/null || return 0 # the tracer is Linux and gcc only: t_depsnone checks the rest
  mkdir -p "$d/bin" "$d/eng/lib" "$d/eng/tools" || fail "the folders"
  printf '#!/usr/bin/env bash\necho run >> "%s"\nexec "%s" "$@"\n' "$d/gcc.runs" "$(command -v gcc)" > "$d/bin/gcc" && chmod +x "$d/bin/gcc" \
    && cp "$SRC/lib/testcache.sh" "$d/eng/lib/" && cp "$SRC/tools/libconveyor_deps.c" "$d/eng/tools/" || fail "the engine copy"
  sha=$(sha256sum < "$d/eng/tools/libconveyor_deps.c"); sha=${sha:0:16}
  so=$(PATH=$d/bin:$PATH depsbuild "$d/cache" "$d/eng/lib") && again=$(PATH=$d/bin:$PATH depsbuild "$d/cache" "$d/eng/lib") \
    || fail "cachedeps failed: $so $again"
  [ "$so" = "$d/cache/conveyor/libconveyor_deps-$(uname -m)-$sha.so" ] && [ -s "$so" ] && [ "$again" = "$so" ] \
    && [ "$(wc -l < "$d/gcc.runs")" -eq 1 ] || fail "two cachedeps calls: want one build of $d/cache/conveyor/libconveyor_deps-$(uname -m)-$sha.so, got '$so' then '$again', $(wc -l < "$d/gcc.runs") gcc runs"
  echo '// changed' >> "$d/eng/tools/libconveyor_deps.c"
  new=$(PATH=$d/bin:$PATH depsbuild "$d/cache" "$d/eng/lib") || fail "cachedeps after the source changed failed: $new"
  [ "$new" != "$so" ] && [ -s "$new" ] && [ "$(wc -l < "$d/gcc.runs")" -eq 2 ] \
    || fail "cachedeps after the source changed: want a new build, got '$new' (was '$so'), $(wc -l < "$d/gcc.runs") gcc runs"
}

# Bug it catches: a tracer reported as there on macOS (no LD_PRELOAD) or with no gcc, so a run would trust an empty
# manifest. Each says why and builds nothing.
t_depsnone() {
  local d=$T/$CASE out
  mkdir -p "$d/empty" || fail "the folder"
  # P_OS, which portable.sh clears as it is sourced, stands for the system the shell runs on.
  out=$(XDG_CACHE_HOME=$d/cache bash -c '. "$1/lib/portable.sh" && P_OS=Darwin && . "$1/lib/testcache.sh" && cachedeps' _ "$SRC" 2>&1) \
    && fail "cachedeps on macOS succeeded: $out"
  [[ $out == *"unavailable on macOS"* ]] || fail "cachedeps on macOS: want a reason with 'unavailable on macOS', got '$out'"
  out=$(XDG_CACHE_HOME=$d/cache PATH=$d/empty "$BASH" -c '. "$1/lib/portable.sh" && P_OS=Linux && . "$1/lib/testcache.sh" && cachedeps' _ "$SRC" 2>&1) \
    && fail "cachedeps with no gcc on PATH succeeded: $out"
  [[ $out == *"unavailable: no gcc"* ]] || fail "cachedeps with no gcc: want a reason with 'unavailable: no gcc', got '$out'"
  [ ! -e "$d/cache" ] || fail "cachedeps with no tracer made $d/cache"
}
