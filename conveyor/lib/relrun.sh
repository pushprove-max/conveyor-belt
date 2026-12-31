# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# The one writer of the release run's record ($CARDS/release/run.json, commands/release-prep.sh). Each change to it
# (release-prep's relrec() and relstart(), release-scan's dismiss, keep and file, relgone() in lib/pick.sh,
# relfixes() in lib/fulltest.sh and relrelost() in lib/machine.sh) runs relrunjq(), which holds release/run.json.lock
# from its read of the record to its rename, with a temporary file of its own: a change made between another writer's
# read and its write is never lost, and no writer renames another's temporary file.
# relrunjq [--print] <jq arguments, the filter first>: the record made what jq gives of it (-n among the arguments: a
# record that does not read the old one). With --print, the new record is printed too. Fails, and writes nothing, when
# the lock cannot be taken, or jq fails or gives nothing.
# RELREV: a jq def, rev(r): the rev of a patternWarnings written after one of rev r (null for none), each scan and each
# dismiss or keep: the time in milliseconds, or r + 1 when that is not later. So no two writes, not even two scans of
# one commit and tag, of this record or a later run's, have one rev, and a later write's is higher: the Board drops a
# mark at a record of the rev its write's answer names or a later one (commands/release-scan.sh, parts/release-scan.js).
# shellcheck disable=SC2034 # RELREV is read by commands/release-prep.sh and commands/release-scan.sh
RELREV='def rev(r): [(r // 0) + 1, (now * 1000 | floor)] | max;'
# RELCOVOFF: the coverage map's mark (coverage: "running") taken out of an ended run, its state the one its end held
# (endState: relend(), commands/release-prep.sh). Read by relcov(), lib/relcov.sh, relgone(), lib/pick.sh, and the
# owner's stop in lib/fulltest.sh.
# shellcheck disable=SC2034 # RELCOVOFF is read by lib/relcov.sh, lib/pick.sh and lib/fulltest.sh
RELCOVOFF='.state = (.endState // .state) | del(.coverage, .endState)'
# RELREASONS: a jq def, relreasons: the reasons of release/run.json from relrun()'s stderr (relend(),
# commands/release-prep.sh), leaving out test-cache lines (tc:, cachedeps:, "the test cache did not keep", and
# manifest-check errors under testcache/v1/) and push-check progress lines ("before the push, ...", "before the push
# of <sha>, ...", "the push check is off ...", and "after the failed push of <sha>: ..."). Those lines stay in stderr
# (release/run.log). Any other "conveyor: " line is kept, including failed: <file> lines that release-run fixcards
# reads.
# shellcheck disable=SC2034 # RELREASONS is read by commands/release-prep.sh
RELREASONS='def relreasons:
  [split("\n")[] | select(. != "")
    | select(
        (startswith("tc: ")
         or startswith("cachedeps: ")
         or startswith("conveyor: the test cache did not keep ")
         or . == "conveyor: the push check is off (push.check, control push-check): no test file runs before the push"
         or test("^conveyor: before the push(,| of [0-9a-f]+,) ")
         or test("^conveyor: after the failed push of [0-9a-f]+: [0-9]+ files? that failed and [0-9]+ selected for [0-9]+ landings? since; [0-9]+ passed there and do not run again$")
         or ((startswith("conveyor: ") | not) and test("^(.*/)?testcache/v1/[0-9a-f]{16}-(([0-9a-f]{40}|[0-9a-f]{64})-)?[0-9a-f]{64}(\\.calls |, |: )")))
        | not)
    | sub("^conveyor: [a-z-]+: (refused, nothing tagged or released: )?"; "")];'
# RELBESIDE: the record a release-prep beside a release writes in place of run.json (relbesiderec(), lib/reldeploy.sh).
RELBESIDE=''
relrunjq() {
  local f=${RELBESIDE:-$CARDS/release/run.json} lk t='' rc=1 p=''
  [ "${1:-}" != --print ] || { p=1; shift; }
  mkdir -p "${f%/*}" && { exec {lk}>>"$f.lock"; } 2>/dev/null || return 1
  if flock "$lk" && t=$(mktemp "$f.XXXXXX"); then
    jq -c "$@" "$f" > "$t" 2>/dev/null && [ -s "$t" ] && mv -f "$t" "$f" && rc=0
    [ "$rc" = 0 ] || rm -f "$t"
    [ "$rc" != 0 ] || [ -z "$p" ] || cat -- "$f"
  fi
  exec {lk}>&-
  return $rc
}
