#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The engine's unit tests (issue 1620): a case that calls one engine function with its inputs, with no git repository,
# card folder or stub CLI set up (no tests/lib.sh), so it runs in milliseconds where an engine case
# (conveyor/tests/*.test.sh) pays for a scratch repository and a card run. Each unit file here, <name>.unit.sh, names
# the engine file it tests in a `# unit: <path from the repository root>` line, sources that file, and defines its cases
# as `u_<name>() {` functions at the left; a case fails by calling fail <why>, or by a non-zero exit. The Python
# modules' unit files are conveyor/pylib/tests/test_<module>.py, each of conveyor/pylib/<module>.py, and the Foreman's
# conveyor/pylib/tests/foreman/test_<module>.py, each of conveyor/pylib/foreman/<module>.py; each is also of each other
# file it names in a `# unit: <path from the repository root>` line of its own (one a line), run by unittest
# (PYTHONPATH=conveyor python3 -S -m unittest), one process a file, in conveyor/: -m puts the folder it runs in first
# on the path, so a pylib/ or unittest.py in the caller's folder is never loaded.
# Usage: unit.sh [<changed file>...]: with no file, every unit file; else the unit files that name a changed file (a
# Python one: its module or any path in its `# unit:` lines) and each changed unit file, and every unit file when this runner changed. A changed file no
# unit file names selects none. Each shell case runs in a subshell of its own. Prints `FAIL <unit file> <case>: <why>`
# for each failed case and one summary line when a case ran; exit 1 when a case failed. The project's checks
# (.conveyor/checks.sh) run it first, on the change's files.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd -P)
SRC=${HERE%/unit}
ROOT=${SRC%/*}
REL=${HERE#"$ROOT"/}
files=()
for u in "$HERE"/*.unit.sh; do
  [ -f "$u" ] || continue
  if [ $# = 0 ]; then files+=("$u"); continue; fi
  of=$(sed -n 's/^# unit: \([^ ]*\)$/\1/p' "$u")
  for f; do
    case $f in "$REL/${u##*/}"|"$of"|"$REL/unit.sh") files+=("$u"); break ;; esac
  done
done
py=() PYT=$(cd "$HERE/../pylib/tests" 2>/dev/null && pwd -P)
for u in "$PYT"/test_*.py "$PYT"/foreman/test_*.py; do
  [ -f "$u" ] || continue
  if [ $# = 0 ]; then py+=("$u"); continue; fi
  of=$(sed -n 's/^# unit: \([^ ]*\)$/\1/p' "$u")
  d=${u#"$PYT"/} d=${d%"${u##*/}"} # the package folder of its module: foreman/ for pylib/tests/foreman/
  for f; do
    case $f in "${u#"$ROOT"/}"|"${SRC#"$ROOT"/}/pylib/$d${u##*/test_}"|"$REL/unit.sh") py+=("$u"); break ;; esac
    [ -n "$of" ] && grep -qxF -- "$f" <<<"$of" && { py+=("$u"); break; }
  done
done
[ ${#files[@]} -gt 0 ] || [ ${#py[@]} -gt 0 ] || exit 0
start=${EPOCHREALTIME/[.,]/}
n=0; bad=0
for u in "${py[@]}"; do
  m=${u#"$SRC"/}; m=${m%.py}
  out=$(cd "$SRC" && PYTHONPATH="$SRC" python3 -S -m unittest "${m//\//.}" 2>&1) && rc=0 || rc=$?
  r=$(sed -n 's/^Ran \([0-9]*\) tests* in .*/\1/p' <<<"$out")
  n=$((n + ${r:-0}))
  [ "$rc" != 0 ] || continue
  # Each failed or broken case, by its name, with the last line unittest gave for it (the assertion or the error).
  cs=$(sed -nE 's/^(FAIL|ERROR): ([A-Za-z0-9_]+) .*/\2/p' <<<"$out")
  [ -n "$cs" ] || { bad=$((bad + 1)); echo "FAIL ${u#"$ROOT"/}: exit $rc: ${out:-no output}"; continue; }
  for c in $cs; do
    bad=$((bad + 1))
    echo "FAIL ${u#"$ROOT"/} $c: $(awk -v c="$c" '$0 ~ "^(FAIL|ERROR): " c " " { on = 1; head = 1; next }
      on && /^-+$/ { if (head) { head = 0; next } exit } on && /^=+$/ { exit } on && NF { last = $0 } END { print last }' <<<"$out")"
  done
done
for u in "${files[@]}"; do
  for c in $(sed -n 's/^\(u_[A-Za-z0-9_]*\)() {.*/\1/p' "$u"); do
    n=$((n + 1))
    out=$( (
      fail() { echo "$*"; exit 1; }
      # shellcheck source=/dev/null
      . "$u" && "$c"
    ) 2>&1) && continue
    bad=$((bad + 1))
    echo "FAIL ${u#"$ROOT"/} $c: ${out:-exited non-zero with no output}"
  done
done
echo "unit: $n cases of $((${#files[@]} + ${#py[@]})) unit files, $bad failed, $(((${EPOCHREALTIME/[.,]/} - start) / 1000)) ms"
[ "$bad" = 0 ]
