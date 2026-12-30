#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# fnclash.sh <file>...: each function name the shell files define at the top level more than once, in two files or
# twice in one, one line each, `<name>: <file> <file>...` (file names without their folder, a file once per
# definition), sorted; exit 1 when there is one, 2 when a file
# cannot be read. The engine's test runner (conveyor.test.sh) clears each file's helpers before loading the next
# (`case_fns_clear`) and gives each case its own file's snapshot (`run_case`), but duplicate `t_<case>` names still
# collide in `CASE_FILE_IDX` and `$T/casefns/t/`, and a duplicate helper name can still clash with shared setup or
# runner functions (`CASE_KEEP_FN`).
# A case defined twice in one file runs once, as its second, and the runner counts one case more than it runs, so a
# run of every case is not taken for a whole-suite run (releasefixes.test.sh's t_relfixesstopped, ff95d35c2).
# The body of a heredoc is a script written to a file, not a definition of the shell, and is skipped. A comment line
# starts no heredoc (a `# a << outside quotes` comment would hide every definition below it).
# fnclash.sh --production <engine folder>: the same scan of the engine's own files, <folder>/lib/*.sh,
# <folder>/commands/*.sh and <folder>/foreman/*.sh (not their *.test.sh), one line a clash,
# `<name>: <file>:<line> <file>:<line>...` (each path as the folder gives it). conveyor.sh sources lib files and one
# command into one shell, so a second definition replaces the first and the first file's callers run the other
# function (retry.sh's again() replaced the again() of lib/donewhen.sh). In this mode alone, the one line
# `# fnclash: allow <name>: <why>`, at the start of the line directly above the definition of <name>, takes that
# definition out of the scan: only for a file that never shares a shell with the other (a foreman script, a file run
# only as its own script). Any other line that starts `# fnclash:`, or the marker over a line that is no definition
# or a definition of another name, exits 2 naming its file and line.
set -uo pipefail
prod=0
if [ "${1:-}" = --production ]; then
  [ $# = 2 ] && [ -d "$2" ] || { echo "usage: fnclash.sh --production <engine folder>" >&2; exit 2; }
  d=${2%/}; set --; prod=1
  for f in "$d"/lib/*.sh "$d"/commands/*.sh "$d"/foreman/*.sh; do
    [ -e "$f" ] && [[ $f != *.test.sh ]] && set -- "$@" "$f"
  done
  [ $# -gt 0 ] || { echo "fnclash.sh: $d holds no lib/, commands/ or foreman/ shell file" >&2; exit 2; }
fi
[ $# -gt 0 ] || { echo "usage: fnclash.sh <file>... | fnclash.sh --production <engine folder>" >&2; exit 2; }
for f in "$@"; do [ -r "$f" ] || { echo "fnclash.sh: cannot read $f" >&2; exit 2; }; done
out=$(awk -v prod="$prod" '
  function nodef(file, line) { printf "fnclash.sh: %s:%d: the allow marker is not directly above a function definition\n", file, line > "/dev/stderr"; bad = 1 }
  FNR == 1 { if (mk) nodef(mf, mk); mk = 0; hd = ""; f = FILENAME; if (!prod) sub(/.*\//, "", f) }
  hd != "" { l = $0; sub(/^\t+/, "", l); if (l == hd) hd = ""; next }
  prod && /^#[ \t]*fnclash:/ {
    if (mk) nodef(mf, mk)
    if ($0 !~ /^# fnclash: allow [A-Za-z_][A-Za-z0-9_]*: [^ \t]/) { printf "fnclash.sh: %s:%d: not the allow marker `# fnclash: allow <name>: <why>`\n", FILENAME, FNR > "/dev/stderr"; bad = 1; mk = 0 }
    else { mk = FNR; mf = FILENAME; mn = $0; sub(/^# fnclash: allow /, "", mn); sub(/:.*/, "", mn) }
    next
  }
  /^[ \t]*#/ { if (mk) nodef(mf, mk); mk = 0; next }
  {
    if (match($0, /^(function[ \t]+)?[A-Za-z_][A-Za-z0-9_]*[ \t]*\(\)/)) {
      n = substr($0, 1, RLENGTH); sub(/^function[ \t]+/, "", n); sub(/[ \t]*\(\)$/, "", n)
      if (mk && n != mn) { printf "fnclash.sh: %s:%d: the allow marker names %s, not the function %s below it\n", mf, mk, mn, n > "/dev/stderr"; bad = 1 }
      if (!mk) { files[n] = files[n] " " f (prod ? ":" FNR : ""); count[n]++ }
    } else if (mk) nodef(mf, mk)
    mk = 0
    s = $0
    while ((i = index(s, "<<")) > 0) {
      r = substr(s, i + 2)
      if (substr(r, 1, 1) == "<") { s = substr(r, 2); continue }
      if (substr(r, 1, 1) == "-") r = substr(r, 2)
      sub(/^[ \t]*/, "", r); sub(/^["\047]/, "", r)
      if (match(r, /^[A-Za-z_][A-Za-z0-9_]*/)) { hd = substr(r, 1, RLENGTH); break }
      s = r
    }
  }
  END { if (mk) nodef(mf, mk); if (bad) exit 2; for (n in count) if (count[n] > 1) print n ":" files[n] }' "$@" | LC_ALL=C sort) || exit 2
[ -z "$out" ] || { printf '%s\n' "$out"; exit 1; }
