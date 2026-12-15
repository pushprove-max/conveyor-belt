#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# testbrief.sh -- <command>...: runs a test command once for a card session, writes its whole output (stdout and stderr)
# to a log file, and prints only a short brief: the lines that tell of a failure, each with its line number in the log
# (at most 40), the last 10 lines of the log (where test runners put their summary), and the log's path; a failed run's
# short output (BRIEFLINES and BRIEFBYTES, below) it prints whole, with the log's path. It exits with
# the command's exit code. A big test log printed whole stays in every later turn of the session (issue #540), so the
# session reads the brief and then only the lines of the log it needs. The command guard
# (conveyor/guards/bash-guardrails.sh) runs a card session's test command through it when the session did not.
# testbrief.sh --from <file> --rc <code>: the same brief of output already run into <file> with exit code <code>; the
# file becomes the log, under its own name, so <file> is gone. The guard's rewritten call uses this form, so its text
# has no `sh -c` script and no `rm`: Claude Code refuses a `sh -c` script that runs rm (issue #967).
# The log is in CONVEYOR_BRIEFS, the card's own folder that goes with the card (conveyor/lib/session.sh builder()),
# when it is set, so none is left in TMPDIR (5,909 were in /tmp, #1238); else in TMPDIR.
dir=${CONVEYOR_BRIEFS:-${TMPDIR:-/tmp}}
usage() { echo "usage: testbrief.sh -- <command>... | testbrief.sh --from <file> --rc <code>" >&2; exit 2; }
if [ "${1-}" = --from ]; then
  [ $# = 4 ] && [ "$3" = --rc ] && [ -f "$2" ] && [[ $4 =~ ^[0-9]+$ ]] || usage
  mkdir -p "$dir" && log=$(mktemp "$dir/testbrief.XXXXXX") && mv -f "$2" "$log" || exit 1
  rc=$4
else
  [ $# -ge 2 ] && [ "$1" = -- ] || usage
  shift
  mkdir -p "$dir" && log=$(mktemp "$dir/testbrief.XXXXXX") || exit 1
  "$@" > "$log" 2>&1
  rc=$?
fi
# Each runner's own word for a failed case or an error: the engine's and the hooks' FAIL, TAP's `not ok`, node's ✖,
# pytest's FAILED, E lines and Traceback, jest's and vitest's FAIL, ✗, × and ●, and a shell's or Python's Error.
pat='(^|[^[:alnum:]_])(FAIL|FAILED|not ok|ERROR|[A-Za-z]*Error:|Traceback)([^[:alnum:]_]|$)|✖|✗|×|●|^E {3}'
n=$(grep -cE "$pat" "$log")
# The log's lines, a last line with no newline counted (wc -l counts only newlines).
lines=$(grep -c '' "$log")
# A failed run whose output is BRIEFLINES lines and BRIEFBYTES bytes or less is printed whole: the filter below would
# drop its stack frames and assertion diffs, which a short output has room for.
BRIEFLINES=80 BRIEFBYTES=6144
if [ "$rc" != 0 ] && [ "$lines" -le "$BRIEFLINES" ] && [ "$(wc -c < "$log" | tr -d ' ')" -le "$BRIEFBYTES" ]; then
  echo "testbrief: the whole output of the failed run:"
  cat "$log"; [ -z "$(tail -c 1 "$log")" ] || echo
  echo "testbrief: exit $rc; the whole output ($lines lines) is in $log."
  exit "$rc"
fi
if [ "$n" -gt 0 ]; then
  echo "testbrief: $n line(s) of failure in the log, with their line numbers:"
  grep -nE "$pat" "$log" | head -n 40 | cut -c 1-400
  [ "$n" -le 40 ] || echo "testbrief: ... $((n - 40)) more in the log"
fi
echo "testbrief: the last lines of the log:"
tail -n 10 "$log" | cut -c 1-400
echo "testbrief: exit $rc; the whole output ($lines lines) is in $log; read a part of it by line range, or search it."
exit $rc
