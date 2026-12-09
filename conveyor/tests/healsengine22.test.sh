#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the function that had the fault: the
# keep of a card's passes in the read-manifest test cache (cardstore(), lib/fullcache.sh) and the read of them once main
# moved (sharedtests(), lib/claim.sh). The landing turn's case of the same batch is in landturn.test.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: cardstore() removed the run's manifests and kept no note of which pass it stored, so sharedtests()
# could only read every kept manifest of the file, another card's older one too. The pass it keeps is named in
# <worktree>.deps/.stored as "<file>\t<key>-<digest>", the name of a file in the cache. The tracer is a stand-in
# (cachedeps()); the manifest is written as the tracer would.
t_h22stored() {
  setup '[]'
  tune '.test.cache = "manifest" | .test.fileCommand = "true"'
  fx_wt ':' a.test.sh 't_a() { :; }'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cachedeps() { echo "$STUB/tracer.so"; }; wt=$FXWT
    mkdir -p "$wt.deps" "$wt.testlog" && printf "%s\n" "== a.test.sh" "-- ok a.test.sh" > "$wt.testlog/a.log" \
      && printf "F a.test.sh\n" > "$wt.deps/a.test.sh" && printf "pass\ta.test.sh\n" > "$wt.rerun" || exit 8
    cardstore "$wt" 1; echo "stored $(cat "$wt.deps/.stored")"; ls "$ST/testcache/v1"'
  local n; n=$(sed -n 's/^stored a\.test\.sh\t//p' "$T/$CASE/run.out")
  [ -n "$n" ] && grep -qxF -- "$n" "$T/$CASE/run.out" \
    || fail "cardstore() did not name the pass it kept in <worktree>.deps/.stored: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: after a fast resolver merge of d.txt, sharedtests() read every kept manifest of b.test.sh, another
# card's older pass that read d.txt too, so this card's pass, which read only b.txt (changed by main with no conflict),
# was dropped and the test ran again. This card's last run kept its pass under the name in <worktree>.deps/.stored: only
# that manifest is read, and the file is kept off. Both kept names give no digest in the worktree (tc_check() misses).
t_h22sharedown() {
  setup '[]'
  tune '.test.cache = "manifest" | .test.fileCommand = "true"'
  fx_wt ':' b.test.sh 't_b() { :; }' b.txt one d.txt four
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cachedeps() { echo "$STUB/tracer.so"; }; wt=$FXWT; k=$(tc_key b.test.sh) && d=$ST/testcache/v1 || exit 8
    own=$k-$(printf "1%.0s" {1..64}) old=$k-$(printf "2%.0s" {1..64})
    mkdir -p "$d" "$wt.deps" && printf "F b.test.sh\nF b.txt\n" > "$d/$own" && printf "F b.test.sh\nF d.txt\n" > "$d/$old" \
      && printf "b.test.sh\t%s\n" "$own" > "$wt.deps/.stored" && printf "main\tb.txt\npass\tb.test.sh\n" > "$wt.rerun" || exit 8
    sharedtests "$wt" d.txt; echo "rerun $(paste -sd, "$wt.rerun")"'
  grep -qx 'rerun main'$'\t''b.txt,pass'$'\t''b.test.sh,off'$'\t''b.test.sh' "$T/$CASE/run.out" \
    && grep -q 'the fast resolver merged no file it read, so the test does not run again' "$T/$CASE/run.out" \
    || fail "an older manifest of another card that read the merged file dropped this card's own pass: $(cat "$T/$CASE/run.out")"
}
