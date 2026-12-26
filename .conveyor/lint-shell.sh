#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The pack's shellcheck lint command: `bash .conveyor/lint-shell.sh <file>...` runs shellcheck on the files, an error
# (-S error) printed as `<file>:<line>:<column>: <level>: <text> [SC<n>]` (-f gcc). A file with no #! line
# is read as bash (-s bash), as the engine's sourced files are. Its exit is the lint command's (docs/configuration.md,
# Lint): 0 no finding, 1 findings, 127 with `lint: missing shellcheck` when shellcheck is not installed, and 2 or more
# when shellcheck could not check the files (its own exit 2 to 4, or another end).
# Warnings are left out: shellcheck reads each file alone, so a name that another sourced file reads looks unused.
if ! command -v shellcheck > /dev/null; then echo "lint: missing shellcheck"; exit 127; fi
bang=() nobang=()
for f in "$@"; do if [ "$(head -c 2 -- "$f" 2>/dev/null)" = '#!' ]; then bang+=("$f"); else nobang+=("$f"); fi; done
(( $# )) || exit 0
. "$(dirname "$0")/../conveyor/lib/portable.sh" || exit 2
jobs=${CONVEYOR_LINT_JOBS-8}
if ! [[ $jobs =~ ^[1-9][0-9]*$ ]]; then
  echo 'lint: set CONVEYOR_LINT_JOBS to a positive integer' >&2
  exit 2
fi
cpus=$(p_ncpu) || { echo 'lint: cannot read CPU count' >&2; exit 2; }
if (( ${#jobs} > ${#cpus} || jobs > cpus )); then jobs=$cpus; fi
tmp=$(mktemp -d) || exit 2
trap 'rm -rf "$tmp"' EXIT

# Drain in launch order so the first execution error wins even if a later batch finishes first.
rc=0 next=0 pids=()
drain() {
  local r=0
  wait "${pids[next]}" || r=$?
  cat "$tmp/$next" || r=2
  if (( rc < 2 && r > rc )); then rc=$r; fi
  next=$((next + 1))
}
batch() {
  local -n files=$1
  local i
  shift
  for ((i=0; i<${#files[@]}; i+=16)); do
    if (( ${#pids[@]} - next >= jobs )); then drain; fi
    shellcheck "$@" -S error -f gcc -- "${files[@]:i:16}" > "$tmp/${#pids[@]}" 2>&1 &
    pids+=("$!")
  done
}
batch bang
batch nobang -s bash
while (( next < ${#pids[@]} )); do drain; done
exit "$rc"
