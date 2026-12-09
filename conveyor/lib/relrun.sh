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
relrunjq() {
  local f=$CARDS/release/run.json lk t='' rc=1 p=''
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
