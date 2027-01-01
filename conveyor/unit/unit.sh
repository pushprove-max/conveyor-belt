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
# (PYTHONPATH=conveyor python3 -S -m unittest), one process a file (four files at a time), in conveyor/: -m puts the folder it runs in first
# on the path, so a pylib/ or unittest.py in the caller's folder is never loaded.
# Usage: unit.sh [<changed file>...]: with no file, every unit file; else the unit files that name a changed file (a
# Python one: its module or any path in its `# unit:` lines) and each changed unit file, and every unit file when this runner changed. A changed file no
# unit file names selects none. Each shell case runs in a subshell of its own. Prints `-- ok <unit file>` for each unit
# file whose cases all passed (with at least one non-skipped case), `FAIL <unit file> <case>: <why>` for each failed
# case and one summary line when a case ran; exit 1 when a case failed. The project's checks
# (.conveyor/checks.sh) run it first, on the change's files.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd -P)
SRC=${HERE%/unit}
ROOT=${SRC%/*}
REL=${HERE#"$ROOT"/}
SRCREL=${SRC#"$ROOT"/}
PYT=$(cd "$HERE/../pylib/tests" 2>/dev/null && pwd -P)
all=0
if [ $# = 0 ]; then
  all=1
else
  for f; do
    if [ "$f" = "$REL/unit.sh" ]; then all=1; break; fi
  done
fi
sh_cand=()
for u in "$HERE"/*.unit.sh; do
  [ -f "$u" ] && sh_cand+=("$u")
done
py_cand=()
if [ -n "$PYT" ]; then
  for u in "$PYT"/test_*.py "$PYT"/foreman/test_*.py; do
    [ -f "$u" ] && py_cand+=("$u")
  done
fi
files=() py=()
if [ "$all" = 1 ]; then
  files=("${sh_cand[@]}")
  py=("${py_cand[@]}")
elif [ $((${#sh_cand[@]} + ${#py_cand[@]})) -gt 0 ]; then
  scan=() idx=() kind=() sh_hit=() py_hit=()
  for i in "${!sh_cand[@]}"; do
    u=${sh_cand[i]} p1="$REL/${u##*/}" hit=0
    for f; do if [ "$f" = "$p1" ]; then hit=1; break; fi; done
    if [ "$hit" = 1 ]; then sh_hit[i]=1; else scan+=("$u"); idx+=("$i"); kind+=(sh); fi
  done
  for i in "${!py_cand[@]}"; do
    u=${py_cand[i]} d=${u#"$PYT"/} d=${d%"${u##*/}"} # the package folder of its module: foreman/ for pylib/tests/foreman/
    p1=${u#"$ROOT"/} p2="$SRCREL/pylib/$d${u##*/test_}" hit=0
    for f; do if [ "$f" = "$p1" ] || [ "$f" = "$p2" ]; then hit=1; break; fi; done
    if [ "$hit" = 1 ]; then py_hit[i]=1; else scan+=("$u"); idx+=("$i"); kind+=(py); fi
  done
  if [ ${#scan[@]} -gt 0 ]; then
    printf -v args '%s\n' "$@"
    matched=$(awk 'NR == FNR { if ($0 != "") want[$0] = 1; next }
      /^# unit: [^ ]+$/ && (substr($0, 9) in want) { print FILENAME; nextfile }' - "${scan[@]}" <<<"$args") || exit 1
    if [ -n "$matched" ]; then
      j=0
      while IFS= read -r hit; do
        [ -n "$hit" ] || continue
        while [ "$j" -lt "${#scan[@]}" ] && [ "${scan[j]}" != "$hit" ]; do j=$((j + 1)); done
        [ "$j" -lt "${#scan[@]}" ] || break
        if [ "${kind[j]}" = sh ]; then sh_hit[${idx[j]}]=1; else py_hit[${idx[j]}]=1; fi
        j=$((j + 1))
      done <<<"$matched"
    fi
  fi
  for i in "${!sh_cand[@]}"; do [ -n "${sh_hit[i]-}" ] && files+=("${sh_cand[i]}"); done
  for i in "${!py_cand[@]}"; do [ -n "${py_hit[i]-}" ] && py+=("${py_cand[i]}"); done
fi
[ ${#files[@]} -gt 0 ] || [ ${#py[@]} -gt 0 ] || exit 0
start=${EPOCHREALTIME/[.,]/}
# One unit file's cases: its lines on stdout, its counts added to n and bad.
pyfile() { # <unit file>
  local u=$1 m out rc r sk skrx cs c
  m=${u#"$SRC"/}; m=${m%.py}
  out=$(cd "$SRC" && PYTHONPATH="$SRC" python3 -S -m unittest "${m//\//.}" 2>&1) && rc=0 || rc=$?
  r=0 sk=0
  if [[ $out =~ (^|$'\n')Ran\ ([0-9]+)\ tests?\ in\ .* ]]; then
    r=${BASH_REMATCH[2]}
    skrx=$'\nOK \\([^)]*skipped=([0-9]+)'
    [[ ${BASH_REMATCH[0]} =~ $skrx ]] && sk=${BASH_REMATCH[1]}
  fi
  n=$((n + r))
  if [ "$rc" = 0 ]; then
    [ "$r" -gt "$sk" ] && echo "-- ok ${u#"$ROOT"/}"
    return
  fi
  # Each failed or broken case, by its name, with the last line unittest gave for it (the assertion or the error).
  cs=$(sed -nE 's/^(FAIL|ERROR): ([A-Za-z0-9_]+) .*/\2/p' <<<"$out")
  [ -n "$cs" ] || { bad=$((bad + 1)); echo "FAIL ${u#"$ROOT"/}: exit $rc: ${out:-no output}"; return; }
  for c in $cs; do
    bad=$((bad + 1))
    echo "FAIL ${u#"$ROOT"/} $c: $(awk -v c="$c" '$0 ~ "^(FAIL|ERROR): " c " " { on = 1; head = 1; next }
      on && /^-+$/ { if (head) { head = 0; next } exit } on && /^=+$/ { exit } on && NF { last = $0 } END { print last }' <<<"$out")"
  done
}
shfile() { # <unit file>
  local u=$1 l c out fbad cs
  cs=()
  while IFS= read -r l || [ -n "$l" ]; do
    [[ $l =~ ^(u_[A-Za-z0-9_]*)\(\)\ \{ ]] && cs+=("${BASH_REMATCH[1]}")
  done < "$u"
  fbad=0
  for c in "${cs[@]}"; do
    n=$((n + 1))
    out=$( (
      fail() { echo "$*"; exit 1; }
      # shellcheck source=/dev/null
      . "$u" && "$c"
    ) 2>&1) && continue
    fbad=$((fbad + 1))
    bad=$((bad + 1))
    echo "FAIL ${u#"$ROOT"/} $c: ${out:-exited non-zero with no output}"
  done
  [ "${#cs[@]}" -gt 0 ] && [ "$fbad" = 0 ] && echo "-- ok ${u#"$ROOT"/}"
}
# The unit files run four at a time, each in a process group of its own, so that a stop ends its children too. A file's
# lines and then its counts go to files of its own in $tmp. They are printed in the order of the list.
tmp=$(mktemp -d) || exit 1
cleanup() {
  local p
  trap '' HUP INT TERM
  for p in $(jobs -p); do kill -TERM -- "-$p" 2>/dev/null; done
  wait 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
n=0; bad=0; next=0; list=("${py[@]}" "${files[@]}")
printed() { # prints each file's lines that are next in the list
  local a b
  while [ -f "$tmp/$next.n" ]; do
    cat "$tmp/$next"; read -r a b < "$tmp/$next.n"; n=$((n + a)) bad=$((bad + b)) next=$((next + 1))
  done
}
for i in "${!list[@]}"; do
  while [ "$(jobs -rp | wc -l)" -ge 4 ]; do wait -n; done
  printed
  set -m
  ( set +m; n=0 bad=0; u=${list[i]}
    if [ "$i" -lt "${#py[@]}" ]; then pyfile "$u"; else shfile "$u"; fi > "$tmp/$i"
    echo "$n $bad" > "$tmp/$i.w"; mv "$tmp/$i.w" "$tmp/$i.n" ) &
  set +m
done
wait
for i in "${!list[@]}"; do
  [ -f "$tmp/$i.n" ] || { echo "FAIL ${list[i]#"$ROOT"/}: its run ended with no result" >> "$tmp/$i"; echo "0 1" > "$tmp/$i.n"; }
done
printed
echo "unit: $n cases of $((${#files[@]} + ${#py[@]})) unit files, $bad failed, $(((${EPOCHREALTIME/[.,]/} - start) / 1000)) ms"
[ "$bad" = 0 ]
