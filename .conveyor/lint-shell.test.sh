#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# A single serial run over every script timed out. Make the first batch wait for the second
# mid-line so a serial run, mixed output or an error chosen by finish order fails.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
cd "$T" || exit 2
mkfifo ready || exit 2
exec 7<>ready
printf '#!/bin/bash\n' > first
printf '#!/bin/bash\n' > second
touch sourced
sysctl() { echo 2; }
nproc() { echo 2; }
shellcheck() {
  if [[ ${!#} == sourced ]]; then
    [[ $1 == -s && $2 == bash ]] || return 5
    shift 2
  fi
  [[ $* == '-S error -f gcc -- '* ]] || return 5
  shift 5
  case "$1" in
    first)
      [[ $# == 16 ]] || return 5
      printf first
      read -r -t 5 <&7 || return 5
      echo ':1:1: error: first' >&2
      return 3 ;;
    second)
      echo 'second:1:1: error: second'
      echo ready >&7
      return 2 ;;
    sourced) echo sourced; return 1 ;;
  esac
}
export -f shellcheck sysctl nproc
files=()
for ((i=0; i<16; i++)); do files+=(first); done
out=$(CONVEYOR_LINT_JOBS=2 bash "$HERE/lint-shell.sh" "${files[@]}" second sourced 2>&1)
rc=$?
if [[ $rc == 3 && $out == $'first:1:1: error: first\nsecond:1:1: error: second\nsourced' ]]; then
  echo 'ok 1 - concurrent ShellCheck batches keep output and errors in order'
else
  echo 'not ok 1 - concurrent ShellCheck batches keep output and errors in order'
  echo "# got exit $rc: $out"
  exit 1
fi

unset -f shellcheck
# The engine's files share variables, so a warning such as "appears unused" is no finding. A file bash cannot read is.
echo 'SHARED=1' > shared.sh
printf '%s\n' 'f() {' '  echo open' > broken.sh
shared=$(bash "$HERE/lint-shell.sh" shared.sh 2>&1); shared_rc=$?
broken=$(bash "$HERE/lint-shell.sh" shared.sh broken.sh 2>&1); broken_rc=$?
if [[ $shared_rc == 0 && -z $shared && $broken_rc == 1 && $broken == broken.sh:*': error: '* && $broken != *shared.sh* ]]; then
  echo 'ok 2 - a warning is no finding, and a parse error is one'
else
  echo 'not ok 2 - a warning is no finding, and a parse error is one'
  echo "# got exit $shared_rc: $shared"
  echo "# got exit $broken_rc: $broken"
  exit 1
fi
