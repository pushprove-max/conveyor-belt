#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The pipefail-exit rule of lint-traps.sh reads only a file that runs under pipefail.
# Bug it catches: a `set -o pipefail` inside a quoted string (a command a test expects, a hook builds) made the file
# count as one that sets pipefail, so its early-exit pipes (`| head -1`) were false findings. A real `set -o pipefail`
# line still makes the same pipe a finding.
# Each case prints one name whether it passes or fails, with its detail on a `#` line after a failure: the bug-card
# check (bugpassed(), conveyor/lib/bugcase.sh) credits a case's pass only under the name it failed with.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
bad=0
# pipe: the head pipes are the fixtures' text, written to a file and never run
printf '%s\n' 'set -u' 'x=$(printf "a\nb\n" | head -1)' 'want="( set -o pipefail; rg a | head -n 200 )"' > "$T/quoted.sh"
# pipe: the head pipe is the fixture's text, written to a file and never run
printf '%s\n' 'set -o pipefail' 'x=$(printf "a\nb\n" | head -1)' > "$T/real.sh"
out=$(cd "$T" && bash "$HERE/lint-traps.sh" quoted.sh 2>&1); rc=$?
if [ "$rc" = 0 ] && [ -z "$out" ]; then echo "ok 1 - quoted set -o pipefail: no finding"
else bad=1; echo "not ok 1 - quoted set -o pipefail: no finding"
  echo "# lint-traps.sh quoted.sh (set -u, a head pipe, set -o pipefail in a string): want no finding, got exit $rc: $out"; fi
out=$(cd "$T" && bash "$HERE/lint-traps.sh" real.sh 2>&1); rc=$?
if [ "$rc" = 1 ] && [ "$out" = 'real.sh:2: pipefail-exit: an early exit kills the writer with SIGPIPE under pipefail' ]; then
  echo "ok 2 - real set -o pipefail: the head pipe is a finding"
else bad=1; echo "not ok 2 - real set -o pipefail: the head pipe is a finding"
  echo "# lint-traps.sh real.sh (set -o pipefail, a head pipe): want the pipefail-exit finding on line 2, got exit $rc: $out"; fi
mkdir -p "$T/conveyor/guards/lib"
printf '%s\n' 'stat -c %Y file' > "$T/conveyor/guards/lib/search.sh"
out=$(cd "$T" && bash "$HERE/lint-traps.sh" conveyor/guards/lib/search.sh 2>&1); rc=$?
if [[ $rc == 1 && $out == 'conveyor/guards/lib/search.sh:1: raw-gnu-stat-date:'* ]]; then
  echo "ok 3 - GNU stat in a shared guard fails portability lint"
else
  bad=1
  echo "not ok 3 - stat -c %Y file in a shared guard got exit $rc: $out"
fi
exit "$bad"
