#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the content-addressed test cache (testcache.sh tc_digest(), tc_check(), tc_store(), tc_prune()). A
# pass is kept with the read manifest of its run and keeps the test off while each path of it is as it was, so a
# missed change keeps off a test whose input changed. The manifests are written by hand: the tracer that writes them
# has its own cases (testcachedeps.test.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# tclib <folder>: sources the engine's testcache.sh into the calling subshell, its passes under <folder>/st, and makes
# <folder>/r: t.sh, a.txt and lst/one.txt, with <folder>/m, the manifest of a run of t.sh that read a.txt, looked for
# gone and listed lst. cachedeps() stands for a tracer that is there, so no case builds it (t_tcnotracer runs the real one).
tclib() {
  # shellcheck disable=SC2034 # STATE is read as testcache.sh is sourced (TESTCACHE)
  ST=$1/st STATE=$1/st/cards.jsonl
  . "$SRC/lib/portable.sh" && . "$SRC/lib/testcache.sh" || fail "testcache.sh did not source"
  cachedeps() { echo "$ST/tracer.so"; }
  mkdir -p "$1/r/lst" && echo t > "$1/r/t.sh" && echo a > "$1/r/a.txt" && echo one > "$1/r/lst/one.txt" \
    && printf 'F a.txt\nM gone\nD lst\n' > "$1/m" || fail "the fixture"
  # m has no `F t.sh` line: the test file's own hash must change the digest, not a manifest line naming it.
}

# Bug it catches: a tool installed apart from bash and the system (a TC_TOOLS name, such as node) updated, or removed
# from PATH, while the test, its command and its inputs stay the same, and the kept pass still keeps the test off. The
# tool is tcnode, a name no host has, so its removal leaves it missing.
t_tctools() {
  local d=$T/$CASE out
  ( tclib "$d"; cd "$d" || exit 1
    # shellcheck disable=SC2034 # TC_TOOLS is read by tc_digest()
    TC_TOOLS=tcnode; mkdir bin && PATH=$d/bin:$PATH || fail "the bin folder"
    # Each tcnode prints its version for `--version` alone, as node prints none with no arguments and an empty stdin.
    # Bug it catches: tc_digest() dropped `--version`, and a tcnode that prints it for any call still showed the update.
    printf '#!/bin/sh\n[ "$*" != --version ] || echo v24.1.0\n' > bin/tcnode && chmod +x bin/tcnode || fail "the tcnode of version 24.1.0"
    tc_store r t.sh m 0 && tc_check r t.sh || fail "tc_check r t.sh with tcnode v24.1.0, right after its pass: want a hit, got a miss"
    printf '#!/bin/sh\n[ "$*" != --version ] || echo v24.2.0\n' > bin/tcnode; tc_check r t.sh && fail "tc_check r t.sh after tcnode went from v24.1.0 to v24.2.0: want a miss, got a hit"
    rm bin/tcnode; tc_check r t.sh && fail "tc_check r t.sh with no tcnode on PATH: want a miss, got a hit"
    # shellcheck disable=SC2034 # TC_TOOLS is read by tc_digest()
    TC_TOOLS='no/de'; out=$(tc_digest r t.sh m 2>&1) && fail "tc_digest with TC_TOOLS='no/de' succeeded"
    [[ $out == *"TC_TOOLS names 'no/de', not a program name"* ]] || fail "tc_digest with TC_TOOLS='no/de': want the name refused, got '$out'"
  ) || fail "see above"
}

# Bug it catches: the default TC_TOOLS left out a linter that .conveyor/test-machine.sh installs on its own into
# /usr/local/bin (a path the tracer does not record), so after its update a kept pass of the test that runs it
# (.conveyor/lint-shell.test.sh, .conveyor/lint-ruff.test.sh) still kept that test off. TC_TOOLS stays as sourced.
# Also: the digest kept only the first line of `--version`, and shellcheck prints its version on the second line (its
# first is the same in each release), so the stand-ins print the real shape of each tool's `--version`.
t_tclinters() {
  local d=$T/$CASE
  # tcver <tool> <version>: a stand-in for <tool> on PATH whose `--version` prints as the real one does.
  tcver() { case $1 in
      shellcheck) printf '#!/bin/sh\nprintf "ShellCheck - shell script analysis tool\\nversion: %s\\nlicense: GNU General Public License, version 3\\n"\n' "$2" ;;
      *) printf '#!/bin/sh\necho "%s %s"\n' "$1" "$2" ;;
    esac > "bin/$1" && chmod +x "bin/$1" || fail "the $1 of version $2"; }
  ( tclib "$d"; cd "$d" || exit 1
    mkdir bin && PATH=$d/bin:$PATH || fail "the bin folder"
    tcver shellcheck 0.10.0; tcver ruff 0.17.5
    tc_store r t.sh m 0 && tc_check r t.sh || fail "tc_check r t.sh with TC_TOOLS='$TC_TOOLS', right after its pass: want a hit, got a miss"
    tcver shellcheck 0.11.0
    tc_check r t.sh && fail "tc_check r t.sh with TC_TOOLS='$TC_TOOLS' after shellcheck went from 0.10.0 to 0.11.0 (on the second line of its --version): want a miss, got a hit"
    tcver shellcheck 0.10.0; tc_check r t.sh || fail "tc_check r t.sh with shellcheck back at 0.10.0: want a hit, got a miss"
    tcver ruff 0.17.6
    ! tc_check r t.sh || fail "tc_check r t.sh with TC_TOOLS='$TC_TOOLS' after ruff went from 0.17.5 to 0.17.6: want a miss, got a hit"
  ) || fail "see above"
}

# Bugs it catches (#2052 D2): a kept pass that keeps the test off though a file it read changed (F), a path it found
# missing was made (M), a file was added in a folder it listed (D, an untracked one too, as a glob sees it), or the test
# file or its command changed; and one that misses on an edit the run never read, so the cache keeps nothing off.
# Each change is undone after its check, so each miss is that change's alone.
t_tcdigest() {
  local d=$T/$CASE
  ( tclib "$d"; cd "$d" || exit 1
    tc_check r t.sh && fail "tc_check r t.sh with nothing stored: want a miss, got a hit"
    tc_store r t.sh m 0 || fail "tc_store r t.sh m 0 failed"
    tc_check r t.sh || fail "tc_check r t.sh right after its pass was stored: want a hit, got a miss"
    echo x > r/other.txt; mkdir r/new; echo x > r/new/b.txt
    tc_check r t.sh || fail "tc_check r t.sh after files it never read were added (other.txt, new/b.txt): want a hit, got a miss"
    echo changed > r/a.txt; tc_check r t.sh && fail "tc_check r t.sh after a.txt (an F line) changed: want a miss, got a hit"
    echo a > r/a.txt; echo g > r/gone; tc_check r t.sh && fail "tc_check r t.sh after gone (an M line) was made: want a miss, got a hit"
    rm r/gone; echo two > r/lst/two.txt; tc_check r t.sh && fail "tc_check r t.sh after lst/two.txt was added in lst (a D line): want a miss, got a hit"
    rm r/lst/two.txt; echo t2 > r/t.sh; tc_check r t.sh && fail "tc_check r t.sh after the test file t.sh changed: want a miss, got a hit"
    echo t > r/t.sh; TC_CMD='bash t.sh --other' tc_check r t.sh && fail "tc_check r t.sh with another command (TC_CMD): want a miss, got a hit"
    tc_check r t.sh || fail "tc_check r t.sh with each change undone: want a hit, got a miss"
  ) || fail "see above"
}

# Bug it catches (#2052 D3): a run that read a path outside the repository (an X line: it is not hermetic) kept as a
# pass, so a later run keeps it off though that outside file changed; and a failed run kept as a pass.
t_tcimpure() {
  local d=$T/$CASE
  ( tclib "$d"; cd "$d" || exit 1
    printf 'F t.sh\nX /etc/conveyor-impure\n' > x
    tc_store r t.sh x 0 || fail "tc_store r t.sh x 0 (an X line) failed"
    tc_check r t.sh && fail "tc_check r t.sh after a pass with an X line: want a miss, got a hit"
    tc_store r t.sh m 1 || fail "tc_store r t.sh m 1 failed"
    tc_check r t.sh && fail "tc_check r t.sh after a run with exit status 1: want a miss, got a hit"
    [ -z "$(ls -A st/testcache/v1 2>/dev/null)" ] || fail "tc_store of an impure and a failed run kept: $(ls -A st/testcache/v1)"
  ) || fail "see above"
}

# Bug it catches: with no tracer (macOS here) a pass kept with no manifest, or a check that hits, so a test whose input
# changed is kept off; the cache misses each time and says why.
t_tcnotracer() {
  local d=$T/$CASE
  ( tclib "$d"; cd "$d" || exit 1
    unset -f cachedeps; . "$SRC/lib/testcache.sh"
    # shellcheck disable=SC2034 # P_OS is read by p_darwin() in cachedeps()
    P_OS=Darwin
    tc_store r t.sh m 0 2> err || fail "tc_store r t.sh m 0 with no tracer failed: $(cat err)"
    [ ! -e st/testcache ] || fail "tc_store r t.sh m 0 with no tracer kept a pass: $(ls -R st/testcache)"
    tc_check r t.sh 2> err && fail "tc_check r t.sh with no tracer: want a miss, got a hit"
    grep -q 'unavailable on macOS' err || fail "tc_check r t.sh with no tracer: want the reason on stderr, got '$(cat err)'"
  ) || fail "see above"
}

# Bug it catches: a manifest line the cache does not understand read as a path (an absolute path or one that climbs
# out with .., a kind it does not know), or an empty or missing manifest kept as a pass of the test file alone. Each
# is refused, naming the line, and nothing is kept.
t_tcbadline() {
  local d=$T/$CASE m out
  ( tclib "$d"; cd "$d" || exit 1
    for m in 'F /etc/passwd' 'M ../up' 'D lst/' 'F a//b' 'Q a.txt' 'F '; do
      printf 'F t.sh\n%s\n' "$m" > bad
      out=$(tc_store r t.sh bad 0 2>&1) && fail "tc_store of a manifest with the line '$m' succeeded"
      [[ $out == *"line 2, is not a read manifest line: $m" ]] || fail "tc_store of a manifest with the line '$m': want the line named, got '$out'"
    done
    : > empty; out=$(tc_store r t.sh empty 0 2>&1) && fail "tc_store of an empty manifest succeeded"
    [[ $out == *"holds no line"* ]] || fail "tc_store of an empty manifest: want 'holds no line', got '$out'"
    out=$(tc_store r t.sh none 0 2>&1) && fail "tc_store of a missing manifest succeeded"
    [[ $out == *"cannot be read"* ]] || fail "tc_store of a missing manifest: want 'cannot be read', got '$out'"
    [ -z "$(ls -A st/testcache/v1 2>/dev/null)" ] || fail "a refused manifest kept a pass: $(ls -A st/testcache/v1)"
  ) || fail "see above"
}

# Bug it catches: the cache pruned by the time a pass was stored, not last used, so a pass hit on each run is dropped
# while one never used again stays; or not pruned at all. With TC_KEEP=2, three tests' passes, the oldest one hit:
# the one stored second and not used since goes. The times are set, not waited for.
t_tcprune() {
  local d=$T/$CASE
  ( tclib "$d"; cd "$d" || exit 1
    # shellcheck disable=SC2034 # TC_KEEP is read by tc_prune()
    TC_KEEP=2; cp r/t.sh r/u.sh; cp r/t.sh r/v.sh
    tc_store r t.sh m 0 && touch -d '2026-01-01' st/testcache/v1/* || fail "the first pass"
    tc_store r u.sh m 0 && touch -d '2026-01-02' "st/testcache/v1/$(tc_key u.sh)"-* || fail "the second pass"
    tc_check r t.sh || fail "tc_check r t.sh: want a hit, got a miss"
    tc_store r v.sh m 0 || fail "the third pass"
    tc_check r t.sh && tc_check r v.sh || fail "after the prune: want the passes of t.sh (hit last) and v.sh (stored last) kept, got $(ls st/testcache/v1)"
    tc_check r u.sh && fail "after the prune: want the pass of u.sh (used least lately) gone, got a hit"
    [ "$(ls st/testcache/v1 | wc -l)" -eq 2 ] || fail "after the prune with TC_KEEP=2: want 2 passes, got $(ls st/testcache/v1)"
  ) || fail "see above"
}
