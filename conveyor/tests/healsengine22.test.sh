#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the function that had the fault: the
# keep of a card's passes in the read-manifest test cache (cardstore(), lib/fullcache.sh) and the read of them once main
# moved (sharedtests(), lib/sharedtests.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"

# Linking the checkout's state collides with setup's state or exposes live state to a fresh scratch engine.
t_ftenginestate() {
  local d=$T/$CASE
  mkdir -p "$d/src/conveyor/state" && ln -s "$SRC/../.conveyor" "$d/src/" && ln -s "$SRC/tests" "$d/src/conveyor/" \
    || fail "the source with state could not be made"
  SRC=$d/src/conveyor ftengine "$d/eng" || fail "the scratch engine could not be installed"
  [ ! -L "$d/eng/conveyor/state" ] || fail "the scratch engine links to the checkout's state"
}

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
      && printf "F a.test.sh\nf %s.rerun\n" "$wt" > "$wt.deps/a.test.sh" && printf "pass\ta.test.sh\n" > "$wt.rerun" || exit 8
    cardstore "$wt" 1; echo "stored $(cat "$wt.deps/.stored")"; ls "$ST/testcache/v1"'
  local n; n=$(sed -n 's/^stored a\.test\.sh\t//p' "$T/$CASE/run.out")
  [ -n "$n" ] && grep -qxF -- "$n" "$T/$CASE/run.out" \
    || fail "cardstore() did not name the pass it kept in <worktree>.deps/.stored: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#3206): fullstore() pruned the cache (tc_prune(), an `ls -t` of up to TC_KEEP files) after each pass
# it kept, not once after the batch. The third store of the batch fails (whichever file fullresults() gives third: its
# order is awk's), after two passes were kept: the one prune comes after that failure, the events log gives the order,
# and each file keeps its only pass despite TC_KEEP=1. A prune before the failure, or none after it, gives other events. A tc_store()
# on its own after that still prunes at once.
t_h22prune() {
  setup '[]'
  tune '.test.cache = "manifest" | .test.fileCommand = "true"'
  fx_wt ':' a.test.sh 't_a() { :; }' b.test.sh 't_b() { :; }' c.test.sh 't_c() { :; }' alone.test.sh true
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cachedeps() { echo "$STUB/tracer.so"; }; eval "realprune() $(declare -f tc_prune | sed 1d)"
    eval "realstore() $(declare -f tc_store | sed 1d)"; ev=$STUB/events; n=0
    tc_prune() { echo prune >> "$ev"; realprune "$@"; }
    tc_store() { n=$((n + 1)); [ "$n" != 3 ] || { TC_STORED=""; echo "store failed" >> "$ev"; return 1; }
      realstore "$@" && echo "store ${TC_STORED:+kept}" >> "$ev"; }
    TC_KEEP=1 wt=$FXWT; d=$ST/testcache/v1
    mkdir -p "$wt.deps" "$wt.testlog" && printf -- "-- ok %s\n" a.test.sh b.test.sh c.test.sh > "$wt.testlog/a.log" \
      && printf "F a.test.sh\n" > "$wt.deps/a.test.sh" && printf "F b.test.sh\n" > "$wt.deps/b.test.sh" \
      && printf "F c.test.sh\n" > "$wt.deps/c.test.sh" || exit 8
    cardstore "$wt" 1; echo "batch $(paste -sd, "$ev") stored $(wc -l < "$wt.deps/.stored") kept $(ls "$d" | wc -l)"
    printf "F c.test.sh\n" > "$STUB/c.m" && tc_store "$wt" alone.test.sh "$STUB/c.m" 0
    echo "alone $(grep -c prune "$ev") kept $(ls "$d" | wc -l)"'
  grep -qx 'batch store kept,store kept,store failed,prune stored 2 kept 2' "$T/$CASE/run.out" \
    && grep -qx 'alone 2 kept 3' "$T/$CASE/run.out" \
    || fail "fullstore() did not prune once after its batch's failed store, or tc_store() on its own did not prune: $(cat "$T/$CASE/run.out")"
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

# Bug it catches (#3157): an engine case file runs git in the card's linked worktree, and git reads the worktree's
# Git folder (<common>/worktrees/<name>) and the common Git folder (config, refs), both outside the checkout:
# cardstore() kept the X lines and tc_store() refused every such pass. The owner's answer: those two folders are
# ignored; any other outside read stays bound. The tracer is a stand-in, as the tracer leaves out each read under
# /tmp, where the fixture is; each manifest holds the lines the tracer writes for a checkout outside it, the paths
# git's own for the fixture's linked worktree. a.test.sh read only the two folders, and a sh-accel builtins library
# in the machine's cache folder (also ignored: the real tracer records none under /tmp, so t_h22realfile cannot show
# it), and the common worktree list, which changes whenever a card starts or ends: kept.
# Each of b, c and d read one more path that is not the card's own: another worktree's folder under
# worktrees/, a PATH lookup in the home folder that found nothing, a path that only starts with the common folder's
# name. Each must stay in the saved manifest.
t_h22owngit() {
  setup '[]'
  tune '.test.cache = "manifest" | .test.fileCommand = "true"'
  fx_wt ':' a.test.sh 't_a() { :; }' b.test.sh 't_b() { :; }' c.test.sh 't_c() { :; }' d.test.sh 't_d() { :; }'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cachedeps() { echo "$STUB/tracer.so"; }; wt=$FXWT
    { read -r g; read -r c; } < <(git -C "$wt" rev-parse --path-format=absolute --git-dir --git-common-dir)
    [[ $g == "$c"/worktrees/* ]] && mkdir -p "$wt.deps" "$wt.testlog" || exit 8
    for t in a b c d; do printf "%s\n" "== $t.test.sh" "-- ok $t.test.sh" >> "$wt.testlog/run.log"
      printf "%s\n" "F $t.test.sh" "f $g/HEAD" "f $g/commondir" "f $c/config" "m $c/packed-refs" "m $c/refs/heads/HEAD" > "$wt.deps/$t.test.sh"; done
    printf "f %s\n" "${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/builtins-x86_64-bash5.1-0123456789abcdef.so" >> "$wt.deps/a.test.sh"
    printf "d %s\n" "$c/worktrees" >> "$wt.deps/a.test.sh"
    printf "m %s\n" "$c/worktrees/c8/HEAD" >> "$wt.deps/b.test.sh"; printf "m %s\n" "$HOME/.local/bin/git" >> "$wt.deps/c.test.sh"
    printf "m %s\n" "${c}x/config" >> "$wt.deps/d.test.sh"; printf "pass\t%s.test.sh\n" a b c d > "$wt.rerun" || exit 8
    cardstore "$wt" 1
    while read -r f key; do
      echo "$f $(grep -c "^[fmd] " "$ST/testcache/v1/$key")"
    done < "$wt.deps/.stored"'
  [ "$(grep "^[abcd]\.test.sh " "$T/$CASE/run.out" | sort)" = "$(printf "%s.test.sh %s\n" a 0 b 1 c 1 d 1)" ] \
    || fail "wrong outside reads after filtering the worktree Git folders: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#3157), through the real caller: a card's run (tests()) gives each engine case file to
# .conveyor/test-file.sh in the card's linked worktree; ga runs git there as conveyor/tests/lib.sh does at its start, gb
# runs git in another card's worktree too. Only gb's pass depends on that other folder. The real
# tracer leaves out each read under /tmp, where the fixture is, so a git on the run's PATH stands in for it: each git
# run writes to the run's manifest the case file and, as d lines, the Git folders git names for it (rev-parse). With
# no run of the case file there is no manifest, and nothing is kept.
t_h22gitrun() {
  local b=$T/$CASE/gbin f
  setup '[]'
  tune --arg c 'bash .conveyor/test-file.sh' '.test.cache = "manifest" | .test.fileCommand = $c'
  mkdir -p "$b" "$R/.conveyor" "$R/conveyor/tests" && cp "$SRC/../.conveyor/test-file.sh" "$SRC/../.conveyor/test-share.sh" "$R/.conveyor/" \
    || fail "the one-file runner could not be copied into main"
  # stub: the tracer stand-in named above; it runs the real git after it writes its lines
  printf '%s\n' '#!/usr/bin/env bash' 'd=.; [ "${1:-}" != -C ] || d=$2; f=${CONVEYOR_DEPS_OUT##*/}' \
    "[ -z \"\${CONVEYOR_DEPS_OUT:-}\" ] || { echo \"F \${f//://}\"; $(type -P git) -C \"\$d\" rev-parse --path-format=absolute --git-dir --git-common-dir |" \
    "PYTHONPATH='$SRC/pylib' python3 -c 'import os, sys, testdeps
for line in sys.stdin.buffer:
    p = line.rstrip(b\"\\n\")
    sys.stdout.buffer.write(b\"d \" + p + b\"\\t\" + testdeps.version(b\"d\", p, os.lstat(p)) + b\"\\n\")'; } >> \"\$CONVEYOR_DEPS_OUT\"" \
    "exec $(type -P git) \"\$@\"" > "$b/git" && chmod +x "$b/git" || fail "the tracer stand-in could not be made"
  for f in ga gb; do
    printf '%s\n' '#!/usr/bin/env bash' 'git -C "$(cd "$(dirname "$0")/../.." && pwd -P)" rev-parse -q --verify HEAD > /dev/null || exit 1' > "$R/conveyor/tests/$f.test.sh"
  done
  printf '%s\n' "git -C '$T/$CASE/cards/c8' rev-parse -q --verify HEAD > /dev/null || exit 1" >> "$R/conveyor/tests/gb.test.sh"
  # The fixture's main ignores conveyor/ (its state folder): the case files are added with -f, as the engine's are tracked.
  git -C "$R" add -f .conveyor conveyor/tests || fail "main's case files could not be added"
  fx_wt 'echo "echo ok" >> conveyor/tests/ga.test.sh; echo "echo ok" >> conveyor/tests/gb.test.sh'
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c8" || fail "the other card's worktree could not be made"
  # The tracer env of the run that runs this file (LD_PRELOAD, CONVEYOR_DEPS_*) goes first: the stand-in git would
  # write the fixture's lines to that run's manifest.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'unset LD_PRELOAD CONVEYOR_DEPS_OUT CONVEYOR_DEPS_ROOT CONVEYOR_DEPS_DIR CONVEYOR_DEPS_LIB
    cachedeps() { echo "$STUB/tracer.so"; }; PATH='"$b"':$PATH; tests "$FXWT"; echo "rc $?"
    while read -r f key; do echo "$f $(grep -c "^d " "$ST/testcache/v1/$key")"; done < "$FXWT.deps/.stored"'
  # The fixture run's output is indented: its own `== <file>` and `-- ok <file>` lines would be read by the run of
  # this file as files it ran.
  grep -qx 'rc 0' "$T/$CASE/run.out" && grep -qx 'conveyor/tests/ga.test.sh 0' "$T/$CASE/run.out" && grep -qx 'conveyor/tests/gb.test.sh 1' "$T/$CASE/run.out" \
    || fail "the card did not bind only the other worktree: $(cat "$T/$CASE/run.out" "$FXWT.test" 2>&1 | sed 's/^/  | /')"
}

# Bug it catches: a real engine case file, run by a card's run (tests()) under the real read-manifest tracer in the
# card's linked worktree, read host files: Git's system config (/etc/gitconfig) and the user's (~/.gitconfig, through
# the run's git config), jq's ~/.jq, the machine's host file, and each PATH folder outside /usr where a program was
# looked for and missed. And (the release suite of 1.43.0, whose runner had no XDG_DATA_HOME) the cases' engine
# looked for the machine's versions folder (VERSIONS, lib/paths.sh) under the XDG_DATA_HOME the traced run is given
# (fileeach()), as lib.sh let it through to the cases: its cd read the home, which is not there. These reads used to
# prevent reuse. The real tracer records no read under /tmp,
# where the fixture is: the machine's home here, and a PATH folder first on PATH, are paths outside /tmp that do not
# exist, so each lookup in them is recorded. The engine is a copy (a link would be read through to this checkout), with
# one real case file, cardorigin.test.sh: its lib.sh runs git and jq. Node probes the memory limit before
# the Board file runs. A direct lookup and a missing newline path must both survive in the pass.
# Only a run through the file runner exercises the tracer in both runtimes.
t_h22realfile() {
  [[ $OSTYPE == linux* ]] && command -v gcc > /dev/null || return 0 # the real tracer is Linux's, built with gcc (cachedeps())
  local f fs=() board=.claude/scripts/__tests__/dashboard-logic.app-tabs.test.mjs
  setup '[]'
  tune --arg c 'bash .conveyor/test-file.sh' --arg board "$board" '.test.cache = "manifest" | .test.fileCommand = $c
    | .tests.patterns = ["*.test.sh", "*.test.mjs"] | .test.cardSpine = [$board, "outside.test.mjs"]'
  for f in "$board" .claude/dashboard/app-shared.js .claude/dashboard/parts/app-{tabs,pins}.js; do
    mkdir -p "$R/${f%/*}" && cp "$SRC/../$f" "$R/$f" && fs+=("$f") || fail "$f could not be copied"
  done
  mkdir -p "$R/conveyor/tests" && cp "$SRC/../.conveyor/test-file.sh" "$SRC/../.conveyor/test-share.sh" "$R/.conveyor/" \
    || fail "the one-file runner could not be copied into main"
  for f in "$SRC"/*; do case ${f##*/} in tests | foreman | bench | unit | state) continue ;; esac; cp -R "$f" "$R/conveyor/" && fs+=("conveyor/${f##*/}") || fail "$f could not be copied"; done
  mkdir -p "$R/conveyor/foreman" && cp "$SRC/foreman/lanefast.sh" "$R/conveyor/foreman/" && fs+=("conveyor/foreman/lanefast.sh") || fail "lanefast.sh could not be copied"
  for f in lib.sh wait.sh zygcall.sh zygote.sh casemarks.sh ckpt.sh stubs cardorigin.test.sh; do
    cp -R "$SRC/tests/$f" "$R/conveyor/tests/" && fs+=("conveyor/tests/$f") || fail "$f could not be copied"
  done
  # The fixture's main ignores conveyor/ (its state folder): the engine's files are added with -f, as the engine's are tracked.
  git -C "$R" add -f .conveyor "${fs[@]}" || fail "main's engine could not be added"
  fx_wt 'echo "# a change of the card" >> conveyor/tests/cardorigin.test.sh' outside.test.mjs \
    'import { existsSync } from "node:fs"; existsSync("/sys/fs/cgroup/cpu.max"); existsSync("/nonexistent-conveyor\ninput");'
  # The machine as the run finds it: no Git setting of this runner's (lib.sh), the home and a PATH folder outside
  # /tmp, no XDG_DATA_HOME (so the traced run's is under that home), and its own tracer build. The tracer env of the run that runs this file goes first, and the state daemon of
  # this case's slot Zygote (zyg_stdb()): with the sh-accel builtins unset, the inner engine has no stdb_rpc to ask it.
  # For the failure message alone (the release suite of 1.42.0 failed here and no local run did): cardstore() removes
  # the run's manifests, so a copy of them is saved before the real cardstore() runs, and cachedeps() (whose reason
  # cardtrace() drops) is asked again on the open run.out, even when no inode is left for another file.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'unset LD_PRELOAD CONVEYOR_DEPS_OUT CONVEYOR_DEPS_ROOT CONVEYOR_DEPS_DIR CONVEYOR_DEPS_LIB GIT_CONFIG_NOSYSTEM GIT_ATTR_NOSYSTEM GIT_CONFIG_GLOBAL XDG_CONFIG_HOME XDG_DATA_HOME \
      BASH_ENV CONVEYOR_SH_ACCEL_SO CONVEYOR_SH_ACCEL_CACHED_ONLY CONVEYOR_STDB_SOCK CONVEYOR_ZYGOTE
    export HOME=/nonexistent-conveyor-home XDG_CACHE_HOME='"${T@Q}/${CASE@Q}"'/cache PATH=/nonexistent-conveyor-bin:$PATH
    s='"${T@Q}/${CASE@Q}"'/deps.seen; eval "h22_$(declare -f cardstore)"
    cardstore() { [ -z "${2:-}" ] || [ ! -d "$1.deps" ] || { rm -rf "$s" && cp -R "$1.deps" "$s"; }; h22_cardstore "$@"; }
    tests "$FXWT"; echo "rc $?"
    while read -r f key; do
      [ -s "$ST/testcache/v1/$key" ] && echo "stored $f" || echo "missing pass for $f"
    done < "$FXWT.deps/.stored"
    echo "cachedeps:"
    cachedeps 2>&1 > /dev/null
    echo "deps rc $?"'
  grep -qx 'rc 0' "$T/$CASE/run.out" && grep -qx 'stored conveyor/tests/cardorigin.test.sh' "$T/$CASE/run.out" \
    && grep -qxF "stored $board" "$T/$CASE/run.out" && grep -qxF 'stored outside.test.mjs' "$T/$CASE/run.out" \
    && cut -f1 "$T/$CASE/deps.seen/outside.test.mjs" | grep '^[fm] /sys/fs/cgroup/cpu.max$' >/dev/null \
    && grep -qF 'm /nonexistent-conveyor\ninput' "$T/$CASE/deps.seen/outside.test.mjs" \
    || fail "$(h22why "$T/$CASE")
the card must keep the engine, Board and newline passes: $(cat "$T/$CASE/run.out" 2>&1; head -40 "$FXWT.test" 2>&1 | sed 's/^/  | /')"
}
# Why t_h22realfile's run (<case folder>) kept no pass, on one line: the release keeps only a case's FAIL line, cut to
# 200 characters (testfails(), lib/testrun.sh), so this goes first on it: the run's rc, cachedeps() asked again, and
# what the saved manifests show: that no traced run reached cardstore() (cardtrace() or cachedeps() failed), that no
# manifest was written, or the outside reads and newline paths. The copy is taken before fullstore() drops reads (such as
# the host file's), so those show here too. Join the lines after the cachedeps: marker with the retry's rc first.
# The cause comes last on a compiler's line, after its paths (the file it names and the
# place at the line's start), so each path is cut to its file name, and the place and the `cachedeps: ` of each line
# dropped, to keep the cause in those 200.
h22why() { # <case folder>
  local m=() s rc dep=() f
  rc=$(grep -x 'rc [0-9]*' "$1/run.out" 2>/dev/null | paste -sd, -)
  mapfile -t dep < <(sed '1,/^cachedeps:$/d' "$1/run.out")
  if [ "${#dep[@]}" -gt 0 ] && [[ ${dep[-1]} =~ ^deps\ rc\ ([0-9]+)$ ]]; then
    unset 'dep[-1]'; dep=("rc ${BASH_REMATCH[1]}${dep[0]:+:}" "${dep[@]}")
  fi
  [ "${#dep[@]}" -gt 0 ] || dep=(none)
  s="no keep: $rc; cachedeps $(printf '%s\n' "${dep[@]}" | sed -E 's#^cachedeps: ##; s#^/[^ ]*: ##; s#(/[^/ :]+)+/##g' | paste -sd' ' -);"
  if [ ! -d "$1/deps.seen" ]; then echo "$s no traced run reached cardstore()"; return 0; fi
  for f in "$1/deps.seen"/*; do
    [[ -f $f && $f != *.status && $f != *.failed ]] && m+=("$f")
  done
  if [ "${#m[@]}" -eq 0 ]; then echo "$s no manifest was written"; return 0; fi
  echo "$s ${#m[@]} manifest(s), paths: $(grep -h '^[fmd] ' "${m[@]}" | cut -f1 | cut -c3- | LC_ALL=C sort -u | head -40 | paste -sd' ' -)"
}
# A tracer status file hid a missing manifest and doubled the count when the manifest existed.
t_h22whystatus() {
  local d="$T/$CASE/deps.seen" w
  mkdir -p "$d" && printf 'rc 0\ncachedeps:\ndeps rc 0\n' > "$T/$CASE/run.out" \
    && printf 0 > "$d/a.test.sh.status" || fail "could not write the trace status"
  w=$(h22why "$T/$CASE")
  [[ $w == *'no manifest was written' ]] || fail "status counted as a manifest: $w"
  printf '%s\n' 'F local' 'f /file' 'm /missing' 'd /dir' 'm /new\nline' > "$d/a.test.sh" || fail "could not write the manifest"
  w=$(h22why "$T/$CASE")
  [[ $w == *'1 manifest(s), paths: /dir /file /missing /new\nline' ]] || fail "wrong manifest count or outside read: $w"
}
# Bug it catches: h22why() kept only the first line of a multiline gcc error from cachedeps() (the release share full
# while GCC writes the tracer) and took the tracer's `rc 1` for the card run's rc, so the FAIL line, cut to 200
# characters by testfails(), lost the cause; and, with gcc's paths whole (a TMPDIR of .conveyor/test-file.sh, gcc's
# place at each line's start), the cause was still past the 200 characters testfails() keeps (CUTJQ, lib/failat.sh).
t_h22whymulti() {
  local w kept
  mkdir -p "$T/$CASE/w" && printf '%s\n' 'rc 0' 'stored ' 'cachedeps:' \
    "cachedeps: the read-manifest tracer did not build: /tmp/test-file.ABCDEFGHIJ/f/ccAbCdEf.s: Assembler messages:" \
    "/tmp/test-file.ABCDEFGHIJ/f/ccAbCdEf.s: Fatal error: can't create /tmp/test-file.ABCDEFGHIJ/f/ccGhIjKl.o: No space left on device" \
    'deps rc 1' > "$T/$CASE/w/run.out" || fail "the run's output could not be written"
  w="FAIL [h22realfile]: $(h22why "$T/$CASE/w")"
  [[ $w == "FAIL [h22realfile]: no keep: rc 0; cachedeps rc 1: the read-manifest tracer did not build: ccAbCdEf.s: Assembler messages: Fatal error: can't create ccGhIjKl.o: No space left on device; no traced run reached cardstore()" ]] \
    || fail "h22why() did not join cachedeps()'s multiline error with its rc first and its paths cut, after the run's rc 0 alone: $w"
  kept=$(. "$SRC/lib/failat.sh" && jq -rn --arg l "$w" "$CUTJQ"' $l | cut')
  [[ $kept == *'No space left on device'* ]] || fail "the cause is past what testfails() keeps of the FAIL line: $kept"
}
# Bug it catches: when cachedeps() cannot make its cache folder (the share full), mkdir's error comes before its own
# `cachedeps: <dir> cannot be made` line; h22why() started cachedeps()'s answer at its last `cachedeps: ` line, so the
# FAIL line lost mkdir's `No space left on device`.
t_h22whymkdir() {
  local w
  mkdir -p "$T/$CASE/w" && printf '%s\n' 'rc 0' 'stored ' 'cachedeps:' \
    "mkdir: cannot create directory '/tmp/test-file.ABCDEFGHIJ/h22realfile/cache/conveyor': No space left on device" \
    "cachedeps: /tmp/test-file.ABCDEFGHIJ/h22realfile/cache/conveyor cannot be made" 'deps rc 1' > "$T/$CASE/w/run.out" \
    || fail "the run's output could not be written"
  w=$(h22why "$T/$CASE/w")
  [[ $w == "no keep: rc 0; cachedeps rc 1: mkdir: cannot create directory 'conveyor': No space left on device conveyor cannot be made; no traced run reached cardstore()" ]] \
    || fail "h22why() lost mkdir's cause when only run.out could be written: $w"
}

# Bugs it catches: the traced command shared live data or lost the Board's installed environment.
# The PATH folder and HOME were in
# the run's TMPDIR, outside the TMPDIR each file's runner gets (share_run), so each lookup in them was an outside read;
# and the file's runner loaded the engine's slots library, outside the checkout, to find its shares folder. The tracer
# is a path that is not a library (the loader skips it), so the command runs with no tracer and writes what it got.
t_h22traceenv() {
  local e
  setup '[]'
  printf '%s\n' "slot_pool() { SLOT_DIR=${T@Q}/${CASE@Q}/slots; }" > "$T/$CASE/slots.sh" \
    && printf '%s\n' 'test -f "$XDG_DATA_HOME/conveyor/board-venv/tool" && printf "%s\n" "$XDG_DATA_HOME" "$HOME" "${PATH%%:*}" "$CONVEYOR_TEST_SHARES" "$CONVEYOR_TEST_SLOTWAIT" > "$OUT"
      jq -c .reserveCores "$XDG_CONFIG_HOME/conveyor/host.json" >> "$OUT"' > "$T/$CASE/show.sh" \
    && mkdir -p "$T/$CASE/tmpfs" || fail "the stand-in slots library or command could not be made"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'unset XDG_DATA_HOME; export TMPDIR='"${T@Q}/${CASE@Q}"'/tmpfs OUT='"${T@Q}/${CASE@Q}"'/env CONVEYOR_TEST_SLOTS='"${T@Q}/${CASE@Q}"'/slots.sh \
      CONVEYOR_DEPS_DIR='"${T@Q}/${CASE@Q}"' CONVEYOR_DEPS_LIB=/nonexistent-tracer.so
    mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -n "{reserveCores:[2,3]}" > "$XDG_CONFIG_HOME/conveyor/host.json" &&
    mkdir -p "$HOME/.local/share/conveyor/board-venv" && touch "$HOME/.local/share/conveyor/board-venv/tool" &&
    (cd "$R" && fileeach one "bash '"${T@Q}/${CASE@Q}"'/show.sh" "" "" '"${T@Q}/${CASE@Q}"'/files.log a.test.sh) 2> /dev/null'
  mapfile -t e < "$T/$CASE/env" || fail "the traced command did not run: $(cat "$T/$CASE/run.out")"
  [ "${e[0]}" = "${e[1]}/.local/share" ] || fail "the traced command shared the machine's data: ${e[0]}"
  [ "${e[5]:-}" = '[2,3]' ] || fail "the private host file lost the reserved cores"
  [ "${e[3]}" = "$T/$CASE/slots/shares" ] || fail "the traced command was not given the shares folder of the slots library: '${e[3]}'"
  [[ ${e[4]} == "${e[2]}"/conveyor-slotwait.* ]] || fail "the slot timer escaped the traced run's private folder: ${e[4]}"
  local p
  for p in "${e[2]}" "${e[1]}"; do
    case $p/ in "$T/$CASE/tmpfs"/*) fail "the traced command's PATH folder or HOME $p is in the run's TMPDIR" ;; /tmp/*) ;; *) fail "the traced command's PATH folder or HOME $p is not in /tmp" ;; esac
  done
  [ ! -e "${e[2]}" ] || fail "the traced run's PATH folder ${e[2]} was left after the run"
}

# Bug it catches: a traced file's runner, given the shares folder in CONVEYOR_TEST_SHARES, loaded no slots library, so
# slot_held was not defined; share_room() read that as a share no process holds and removed the share of another file
# that still ran. The runner is the checkout's .conveyor/test-share.sh in a new bash, so no function of the engine
# leaks in; the other file's share is held by an flock of this shell. testTmpWaitSec 0, so share_room() does not wait.
t_h22tracedshare() {
  local d=$T/$CASE/shares fd kept
  mkdir -p "$d" "$T/$CASE/tmp" "$T/$CASE/cfg/conveyor" && printf '{"testTmpMB": 1, "testTmpWaitSec": 0}\n' > "$T/$CASE/cfg/conveyor/host.json" \
    && printf '1\tother\t/other\n' > "$d/r.live" && exec {fd}>> "$d/r.live" && flock "$fd" || fail "the held share could not be made"
  # shellcheck disable=SC2016 # expanded in the new bash
  (cd "$SRC/.." && CONVEYOR_TEST_SHARES=$d XDG_CONFIG_HOME=$T/$CASE/cfg D=$T/$CASE/tmp bash -c \
    '. .conveyor/test-share.sh && share_init "$D" || exit 1
      share_free() { echo 4096; }
      share_room "$D/f" &&
      [[ $SHARE_RES == "$CONVEYOR_TEST_SHARES"/r.* && $SHARE_RES != "$CONVEYOR_TEST_SHARES/r.live" && -s $SHARE_RES ]]' > "$T/$CASE/run.out" 2>&1) \
    || fail "the traced runner took no reservation beside r.live: $(cat "$T/$CASE/run.out")"
  [ -e "$d/r.live" ]; kept=$?
  exec {fd}>&-
  [ "$kept" = 0 ] || fail "the traced runner removed the share another file still holds: $(cat "$T/$CASE/run.out")"
}
