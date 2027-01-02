# SPDX-License-Identifier: Apache-2.0
# Whether an input of the kept snapshot changed after its build began (KEPT's time is when that build began). The map's
# folder (M) counts by its own time as well as by its map files': a run's progress file that is removed (mapend(), as
# `testmap stop` ends a build) is newer than nothing, but its removal dates the folder. The host file (testTmpfs, read
# by spnow() in pylib/snapshot/suite.py) and the suite's timings (SUITERUNS, lib/testlist.sh) are named here
# before the libraries load. The test actions' records and output (TESTACTS, lib/paths.sh: a suite
# plan's progress) count too. Of the test actions' folder, its files count but not the folder's own time or neverloads, which
# the build itself writes (testfiles.sh), so a build would make the next one due. GitHub's limit (GHLIMIT, health's
# reason while it lasts) and the benchmark runs file (bench/swe/runs.jsonl, the bench part's runsKey: `bench swe runs
# archive` changes it alone) count too. `bench swe runs delete` of the last run removes runs.jsonl: a runs file there
# or not as it was when the kept build began (KEPTRUNS, 1 or 0, which snapkeep keeps with the snapshot) makes it due.
# With no such line (an older engine's build), the benchmark folder (sw) counts by its own time as M does. Bug: it
# always did, and a build that wrote the benchmark's versions.json there (putversions(), pylib/snapshot/bench.py)
# made the next build due. Of the benchmark folder's files, board.json counts too: a running benchmark rewrites it at
# each task (swe_live(), bench/swe.sh), and the build reads it but never writes it. Bug: with KEPTRUNS set it did not,
# and the Benchmarks tab showed the task before until the kept snapshot was SNAPOLD old.
# The pack (M/project.json: its test.map, say), the map file the project keeps itself (KEPTMAP: the one the kept build
# read, as snapkeep names it) and the release run's record (release/run.json, which `release-run stop` writes alone) count
# too: each is edited in place, which dates no folder. So do the release hold (RELHOLD, lib/push.sh: relhold() writes
# in place the version of the run that holds it, which relwait() reads) and the flaky-test record (FLAKY, lib/flaky.sh:
# flakyreopened() writes it in a GitHub ask, only when it changed), which flakyput() replaces with a rename: that dates
# only the state folder, which is no input. Both are named as SUITERUNS is. KEPTMAP and KEPTRUNS are read with a
# builtin: no program more on a read. KEPTMAP's second line is 1 or 0: the map file there or not as the kept build
# began; there or not now as it was not makes the snapshot due, as KEPTRUNS does for runs.jsonl (no such line: an
# older engine's build). Bug: a map file removed outside .conveyor dates no folder that counts, so the Board kept the
# old map until the kept snapshot was SNAPOLD old.
# snapwanted runs before install.sh loads the update cache reader.
. "$HERE/lib/selfupdate.sh" || exit 1
KEPTMAP=$KEPT.map KEPTRUNS=$KEPT.runs KEPTREAD=$KEPT.records KEPTGHC=$KEPT.githubjobs
# The roots and match patterns snapinputs() passes to find. Keep both in one place so the watch test checks every
# input snapinputs() reads.
snapinputlist() {
  local M=$MAIN/.conveyor ta=$TESTACTS sw=$ST/bench/swe ghc=$ST/github-checks
  SNAP_INPUTS=("$STATE" "$RETRIED" "$CONTROL" "$ST/pushed" "$ST/declined.jsonl" "$ST/limit.jsonl" "$ST/maintest.json" "$ST/loop.json" "$ISSUESREAD" "$CARDS" "$M"
    "$(_su_cache_path)" "$DEFAULT_VERSION"
    "$ST/record.error" "$ST/outside-cost.json" "$DISPATCHLOG" "$HOST" "${STATE%/*}/suiteruns.jsonl" "${STATE%/*}/flaky.json" "${STATE%/*}/release.hold" "$ST/suite-actions-probe.json" "$ta" "$ghc" "$M/project.json" "$CARDS/release/run.json" "$CARDS/release/prep.json" "$GHLIMIT" "$sw")
  SNAP_MATCHES=("$CARDS/*.answered" "$sw/runs.jsonl" "$sw/board.json" "$M/test-map.json" "$M/test-map.run.json" "$M/test-map.build.json" "$M/project.json" "$CARDS/release/run.json" "$CARDS/release/prep.json" "$ghc/*-job.json" "$ghc/*-setup.json")
}
# Sorted list of present githubJobs/probe/prep JSON state files (builtins only) so snapinputs() detects removals.
snapghclist() {
  local ghc=$ST/github-checks p ng=0
  shopt -q nullglob && ng=1 || shopt -s nullglob
  for p in "$ST/suite-actions-probe.json" "$CARDS/release/prep.json" "$ghc"/*-job.json "$ghc"/*-setup.json; do
    [ -e "$p" ] && printf '%s\n' "$p"
  done
  [ "$ng" = 1 ] || shopt -u nullglob
  return 0
}
snapinputs() {
  local M=$MAIN/.conveyor ta=$TESTACTS sw=$ST/bench/swe ghc=$ST/github-checks mp='' me='' own=() rw='' fault='' swd=() p match=() gh_cur='' gh_was=''
  local SNAP_INPUTS=() SNAP_MATCHES=()
  snapinputlist
  local f=("${SNAP_INPUTS[@]}")
  { { read -r mp && { read -r me || :; }; } < "$KEPTMAP"; } 2>/dev/null
  if [ -n "$mp" ]; then
    case $me in
      1) [ -e "$mp" ] || return 0 ;;
      0) [ ! -e "$mp" ] || return 0 ;;
    esac
    f+=("$mp"); own=(-o -path "$mp")
  fi
  if [ -e "$KEPTGHC" ]; then
    gh_cur=$(snapghclist)
    { IFS= read -r -d '' gh_was || :; } < "$KEPTGHC" 2>/dev/null
    [ "$gh_cur" = "${gh_was%$'\n'}" ] || return 0
  fi
  { { read -r rw && read -r fault; } < "$KEPTRUNS"; } 2>/dev/null
  if [ "$fault" = 1 ] && [ ! -e "$ST/record.error" ]; then return 0; fi
  case $rw in
    1) [ -e "$sw/runs.jsonl" ] || return 0; swd=(! -path "$sw") ;;
    0) [ ! -e "$sw/runs.jsonl" ] || return 0; swd=(! -path "$sw") ;;
  esac
  for p in "${SNAP_MATCHES[@]}"; do match+=(-o -path "$p"); done
  [ -n "$(find "${f[@]}" -maxdepth 1 \( ! -path "$CARDS" ! -path "$CARDS/*" ! -path "$M/*" ! -path "$ta" ! -path "$ta/neverloads*" ! -path "$ghc" ! -path "$ghc/*" ! -path "$sw/*" "${swd[@]}" "${match[@]}" "${own[@]}" \) \
    -newer "$KEPT" -print -quit 2>/dev/null)" ]
}
snapresting() {
  local until
  { read -r until < "$KEPT.rest"; } 2>/dev/null && [[ $until =~ ^[1-9][0-9]{0,10}$ ]] || return 1
  SNAPWAIT=$((until - EPOCHSECONDS))
  (( SNAPWAIT > 0 && SNAPWAIT <= 300 ))
}
# A changed feed answer can arrive during a build without touching a local input.
snapwanted() {
  snapinputs || { [ "${CONVEYOR_SNAPWHY:-}" = github ] && ! snapghsame; } ||
    { ! snapresting && ! p_newer "$KEPT" "$SNAPOLD"; }
}
