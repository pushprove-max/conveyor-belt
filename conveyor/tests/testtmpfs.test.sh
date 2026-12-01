#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the temp space of a test run, the host file's testTmpfs (lib/testtmpfs.sh testtmpfs() and
# testtmpenv(), testonce() in lib/testrun.sh, share_base() in .conveyor/test-share.sh): "auto" (or unset) picks
# /dev/shm on Linux when this user can write it and it has 2 * the slots * testTmpMB free, else /tmp; false picks /tmp;
# a path picks that folder, unless it is under $HOME; and each test file's testTmpMB share still holds in the folder picked.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# pick <host file JSON> <parallel> [<OSTYPE>]: testtmpfs's output and exit, with $T/$CASE/shm as /dev/shm (made, and
# writable) and <JSON> as the case's host file; OSTYPE linux-gnu unless given.
pick() {
  mkdir -p "$T/$CASE/shm" "$XDG_CONFIG_HOME/conveyor" && printf '%s\n' "$1" > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the fixture"
  ( . "$SRC/lib/testtmpfs.sh" && OSTYPE=${3:-linux-gnu} CONVEYOR_TEST_SHM=$T/$CASE/shm testtmpfs "$2"; echo "exit $?" )
}

# Bug it catches: test runs wrote their temp files to /tmp on disk though /dev/shm (RAM) had room, or took /dev/shm
# with too little room for the shares of the test files that run at once, or on a system that has no such tmpfs.
t_testtmpfsauto() {
  local s=$T/$CASE/shm f mb got
  f=$(df -Pk "$T" | awk 'NR == 2 { print $4 }')
  [ "$f" -ge 30720 ] || fail "$T has $f KB free, too little for this case"
  got=$(pick '{"testTmpMB": 1}' 1)
  [ "$got" = "$s
exit 0" ] || fail "testtmpfs 1, testTmpfs unset, testTmpMB 1 and a writable shm $s with $f KB free, did not pick it: $got"
  got=$(pick '{"testTmpfs": "auto", "testTmpMB": 1}' 1)
  [ "$got" = "$s
exit 0" ] || fail "testtmpfs 1, testTmpfs \"auto\", testTmpMB 1 and a writable shm $s with $f KB free, did not pick it: $got"
  # A third of the free space a share: 2 shares fit for one file at once, 4 do not for two.
  mb=$((f / 3072))
  got=$(pick "{\"testTmpMB\": $mb}" 1)
  [ "$got" = "$s
exit 0" ] || fail "testtmpfs 1, testTmpMB $mb (2 shares under the $f KB free in $s), did not pick $s: $got"
  got=$(pick "{\"testTmpMB\": $mb}" 2)
  [ "$got" = "/tmp
exit 0" ] || fail "testtmpfs 2, testTmpMB $mb (4 shares over the $f KB free in $s), did not fall back to /tmp: $got"
  got=$(pick '{"testTmpMB": 9999999}' 1)
  [ "$got" = "/tmp
exit 0" ] || fail "testtmpfs 1, testTmpMB 9999999 (over the $f KB free in $s), did not fall back to /tmp: $got"
  got=$(pick '{"testTmpMB": 1}' 1 darwin23)
  [ "$got" = "/tmp
exit 0" ] || fail "testtmpfs 1 on macOS (OSTYPE darwin23), testTmpMB 1, did not fall back to /tmp: $got"
  rmdir "$s" && got=$( ( . "$SRC/lib/testtmpfs.sh" && OSTYPE=linux-gnu CONVEYOR_TEST_SHM=$s testtmpfs 1; echo "exit $?" ) )
  [ "$got" = "/tmp
exit 0" ] || fail "testtmpfs 1 with no folder $s, testTmpMB 1, did not fall back to /tmp: $got"
}

# Bug it catches: testTmpfs false still put test runs on /dev/shm, an explicit path was not used, or a value the
# engine does not know (a typo, a relative path, true) or a bad testTmpMB was taken as "auto" in silence.
t_testtmpfsoff() {
  local d=$T/$CASE/mine got v
  got=$(pick '{"testTmpfs": false, "testTmpMB": 1}' 1)
  [ "$got" = "/tmp
exit 0" ] || fail "testtmpfs 1, testTmpfs false and a writable shm with room, did not pick /tmp: $got"
  mkdir -p "$d" && got=$(pick "{\"testTmpfs\": \"$d\"}" 1)
  [ "$got" = "$d
exit 0" ] || fail "testtmpfs 1, testTmpfs \"$d\", did not pick that folder: $got"
  got=$(pick "{\"testTmpfs\": \"$d/none\"}" 1)
  [ "$got" = "the host file's testTmpfs ($XDG_CONFIG_HOME/conveyor/host.json) is '$d/none', a folder this user cannot write
exit 1" ] || fail "testtmpfs 1, testTmpfs \"$d/none\" (no such folder), did not refuse it: $got"
  # A writable folder under $HOME: the engine cases would make their folder in /tmp, outside the file's share.
  got=$(HOME=$T/$CASE pick "{\"testTmpfs\": \"$d\"}" 1)
  [ "$got" = "the host file's testTmpfs ($XDG_CONFIG_HOME/conveyor/host.json) is '$d', a folder in your home folder: the engine cases make their folder in /tmp then, outside each test file's share
exit 1" ] || fail "testtmpfs 1, HOME $T/$CASE and testTmpfs \"$d\" (writable, under HOME), did not refuse it: $got"
  for v in true '"tmp"' '""' 3 '"False"'; do
    got=$(pick "{\"testTmpfs\": $v}" 1)
    [ "$got" = "the host file's testTmpfs ($XDG_CONFIG_HOME/conveyor/host.json) is $v: it must be \"auto\", false or the path of a folder from /
exit 1" ] || fail "testtmpfs 1, testTmpfs $v, did not refuse it naming the value: $got"
  done
  got=$(pick '{"testTmpMB": "big"}' 1)
  [ "$got" = "the host file's testTmpMB ($XDG_CONFIG_HOME/conveyor/host.json) is 'big': it must be a whole number of MB from 1
exit 1" ] || fail "testtmpfs 1, testTmpMB \"big\", did not refuse it: $got"
  got=$(pick '{"testTmpfs": ' 1)
  [ "$got" = "the host file $XDG_CONFIG_HOME/conveyor/host.json cannot be read
exit 1" ] || fail "testtmpfs 1, a host file that is not JSON, did not refuse it: $got"
}

# Bug it catches: the card's test step (.conveyor/test-changed.sh), run with no TMPDIR, kept /tmp though testTmpfs picked
# /dev/shm, or the shares of testTmpMB did not hold in the folder picked: a test file that writes past its share there
# must fail alone, as it does in /tmp. Through share_base, share_init and share_run of .conveyor/test-share.sh.
t_testtmpfsshare() {
  local s=$T/$CASE/shm got
  pick '{"testTmpMB": 1}' 1 > /dev/null
  got=$( ( unset TMPDIR SLOT_N; export CONVEYOR_TEST_SLOTS=$SRC/lib/slots.sh CONVEYOR_TEST_SHM=$s OSTYPE=linux-gnu
    . "$SRC/../.conveyor/test-share.sh" && b=$(share_base) && echo "base $b" && mkdir "$b/run" && share_init "$b/run" \
      && echo "space $SPACE" && SHARE_DIR='' SHARE_WAIT=0 share_run lbl "$b/run/f" bash -c 'head -c 2097152 /dev/zero > "$TMPDIR/big"'
    echo "exit $?" ) 2>&1 )
  [[ $got == "base $s
space $(df -Pk "$s" | awk 'NR == 2 { print $NF }')
"*"lbl wrote "*" KB in its temp folder, and its share of the space under "*" is 1024 KB (the host file's testTmpMB, 1 MB): it fails
exit 1" ]] || fail "a test step with no TMPDIR, testTmpMB 1 and a writable shm $s with room, did not make its temp folder there, or a file that wrote 2 MB there did not fail for its share: $got"
}

# Bug it catches: the test command of a card's Test step (testonce) did not get the testTmpfs folder as its TMPDIR.
t_testtmpfsrun() {
  local w=$T/$CASE/wt s=$T/$CASE/shm out
  pick '{"testTmpMB": 1}' 1 > /dev/null
  setup '[]'; git -C "$R" worktree add -q --detach "$w" && mkdir -p "$w.testlog" || fail "the worktree"
  # shellcheck disable=SC2034 # LIVE and STUCK are read by watch(), which testonce() runs
  out=$( ( LIVE=0.2 STUCK=1200; unset TMPDIR; export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards SLOT_HOME=$T/$CASE/slot \
      CONVEYOR_TEST_SHM=$s SLOT_N=1 OSTYPE=linux-gnu
    cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/serve.sh")" && reportask "$w" \
    && testonce "$w" 'printf "%s\n" "$TMPDIR" > "$PWD.tmpdir"' ) 2>&1 ) \
    || fail "the run failed: $out $(cat "$w.test" 2>/dev/null)"
  [ "$(cat "$w.tmpdir")" = "$s" ] || fail "testonce with no TMPDIR, testTmpMB 1 and a writable shm $s with room, gave the command TMPDIR '$(cat "$w.tmpdir")'"
}
