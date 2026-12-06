#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: each case's locks and cards folder are its own (lib.sh), never the machine's or another test run's;
# the environment lib.sh gives a case's processes.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug (#212): cards that test side by side failed each other's engine cases ("release-prep or release is already
# running"), and each failure opened a false "Main is red" card. A case's engine call that names no cards folder of its
# own took the one CONVEYOR_CARDS names in the environment the runner was started in: one machine folder, one release
# lock for every card. Here, with a machine folder whose release lock another run holds named in CONVEYOR_CARDS, lib.sh
# unsets it, and a test run started with it runs the probe below in its own cards folder: nothing is written in the
# machine folder.
t_caselocks() {
  local d=$T/$CASE h out rc
  local M=$d/machine-cards
  mkdir -p "$M/release" "$d/config/conveyor" && echo "{\"testSlots\": 1, \"testSlotsDir\": \"$d/slots\"}" > "$d/config/conveyor/host.json" \
    && exec {h}>>"$M/release/lock" && flock -n "$h" || fail "the fixture could not be made"
  out=$( (export CONVEYOR_CARDS=$M; . "$SRC/tests/lib.sh" {h}>&-; echo "${CONVEYOR_CARDS-unset}") 2>&1)
  [ "$out" = unset ] || { exec {h}>&-; fail "lib.sh sourced with CONVEYOR_CARDS=$M left it set: $out"; }
  # One real test run: only the runner shows what reaches a case after lib.sh, and a runner that set CONVEYOR_CARDS
  # again after sourcing lib.sh passes the check above, but its probe finds the held lock.
  XDG_CONFIG_HOME=$d/config CONVEYOR_CARDS=$M CONVEYOR_SHELL_TEST_CASE=caselockprobe \
    timeout "$(loadlimit 120)" bash "$SRC/conveyor.test.sh" > "$d/run.out" 2>&1 {h}>&-
  rc=$?; exec {h}>&-
  [ $rc = 0 ] || fail "a test run started with CONVEYOR_CARDS=$M failed its probe (exit $rc): $(cat "$d/run.out")"
  [ "$(ls -A "$M/release")" = lock ] || fail "a case wrote in the machine's cards folder: $(ls -A "$M/release")"
}
# release-prep, called in the environment the runner gives each case and with no cards folder of its own, takes the
# release lock of its own folder, beside its own main: it starts, and its run record is in that folder. The case above
# runs it with a machine folder's lock held.
t_caselockprobe() {
  local out
  setup '[]'; tune '.test.full = "true"'
  out=$(CONVEYOR_MAIN=$R bash "$SRC/conveyor.sh" release-prep 1.1.0 2>&1)
  ! grep -q 'already running' <<<"$out" || fail "release-prep took a release lock another run holds: $out"
  compgen -G "$T/$CASE/conveyor-cards*/release/run.json" > /dev/null \
    || fail "release-prep did not start in the case's own cards folder: $out"
}

# Bug (#2988): nothing in lib.sh set glibc's huge page setting, so the processes a case starts took the allocator's
# memory in 4 KB pages and each fork copied thousands of page table entries; or lib.sh set it where it is off. A child
# of a shell that sourced lib.sh, on a fixture host whose mode file shows madvise, has glibc.malloc.hugetlb=1 in
# GLIBC_TUNABLES (on macOS: none); with the mode never, or CONVEYOR_TEST_HUGETLB=0, it has none. The helper's other
# inputs are u_hugetlb's (unit/portable.unit.sh).
t_casehugetlb() {
  local d=$T/$CASE m on=glibc.malloc.hugetlb=1 got
  for m in madvise never; do
    mkdir -p "$d/$m/sys/kernel/mm/transparent_hugepage" \
      && echo "always madvise never" | sed "s/$m/[$m]/" > "$d/$m/sys/kernel/mm/transparent_hugepage/enabled" \
      || fail "the fixture could not be made"
  done
  ! p_darwin || on='unset'
  # The GLIBC_TUNABLES a child of a shell that sourced lib.sh gets, or "unset": <fixture host> [<CONVEYOR_TEST_HUGETLB>]
  hl() {
    (unset GLIBC_TUNABLES CONVEYOR_TEST_HUGETLB; export CONVEYOR_TEST_HOSTROOT=$d/$1
      [ -z "${2:-}" ] || export CONVEYOR_TEST_HUGETLB=$2
      . "$SRC/tests/lib.sh"; bash -c 'printf %s "${GLIBC_TUNABLES-unset}"') 2>&1
  }
  got=$(hl madvise) && [ "$got" = "$on" ] || fail "mode madvise: a case's child got $got, not $on"
  got=$(hl never) && [ "$got" = unset ] || fail "mode never: a case's child got $got"
  got=$(hl madvise 0) && [ "$got" = unset ] || fail "CONVEYOR_TEST_HUGETLB=0: a case's child got $got"
}
