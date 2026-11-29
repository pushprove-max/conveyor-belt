#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The lint script for three bash traps (lint-traps.sh), each found before only by a model review at P1: a
# space-joined list given to `jq --argjson` as `"[${x# }]"` (invalid JSON for two or more items), a pipe reader that
# exits early under pipefail (the writer dies of SIGPIPE and the pipe fails), and `$BASHPID` inside `$(...)` (it names
# the subshell, which has exited). Each bad line must be a finding the engine reads; its good form, and a bad line
# with `# lint-traps: <why>` above it, must not.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
n=0; bad=0
ok() { n=$((n + 1)); echo "ok $n - $1"; }
no() { n=$((n + 1)); bad=1; echo "not ok $n - $1"; }
# shellcheck source=/dev/null
. "$HERE/../conveyor/lib/lint.sh"
# check <name> <want: the finding's rule, or empty for none> <line>...: lint-traps.sh on <name>.sh, a file of the line
# $PRE (default `set -o pipefail`) and the lines, must exit 1 with the one finding <want> on the last line, as the
# engine reads it, or exit 0 with no output.
check() {
  local name=$1 want=$2 rc=0 out found; shift 2
  mkdir -p "$(dirname "$T/$name.sh")"; printf '%s\n' "${PRE-set -o pipefail}" "$@" > "$T/$name.sh"
  out=$(cd "$T" && bash "$HERE/lint-traps.sh" "$name.sh" 2>&1) || rc=$?
  if [ -z "$want" ]; then
    [ "$rc" = 0 ] && [ -z "$out" ] && ok "$name: no finding" || no "$name: lines $*: want no finding, got exit $rc: $out"
    return
  fi
  printf '%s\n' "$out" > "$T/$name.out"; printf '%s.sh\0' "$name" > "$T/$name.paths"
  found=$(lintfindings "$T/$name.out" "$T/$name.paths" | jq -sc 'map([.line, .code])')
  [ "$rc" = 1 ] && [ "$found" = "[[$(($# + 1)),\"$want:\"]]" ] && ok "$name: a $want finding" \
    || no "$name: lines $*: want one $want finding on line $(($# + 1)), got exit $rc, engine read $found: $out"
}

# Bug T1: a space-joined list made into a JSON array passed the lint (two items give `[a b]`, which jq refuses).
# lint-traps: the bad line is the fixture's text, never run
check argjson-bad argjson-list 'jq -n --argjson ch "[${ch# }]" "\$ch"'
check argjson-good '' "jq -n --argjson ch \"\$(jq -cn '\$ARGS.positional' --args a b)\" '\$ch'"
# Bug: a list joined with commas, which is JSON, was a finding.
check argjson-comma '' 'jq -n --argjson ch "[${ch#,}]" --argjson t "[$t1,$t2]" "\$ch + \$t"'
# Bug T2: a reader that exits early on a pipe passed the lint (git show dies of SIGPIPE, and pipefail fails the pipe).
check pipe-bad pipefail-exit "git show \"\$r\" | awk 'NR == 2 { print; exit }'"
check pipe-good '' "awk 'NR == 2 { print }' <(git show \"\$r\")"
# Bug: an exit in awk's END block, which runs after awk has read all, was a finding.
check pipe-end '' "git show \"\$r\" | awk 'NR == 2 { f = 1 } END { exit !f }'"
# Bug: a file that does not set pipefail, where the pipe's status is the reader's, was a finding; a file the engine
# sources (conveyor/lib/), which runs under conveyor.sh's pipefail, must still be one.
PRE='set -u' check pipe-nopipefail '' "git show \"\$r\" | awk 'NR == 2 { print; exit }'"
PRE='set -u' check conveyor/lib/pipe-sourced pipefail-exit "git show \"\$r\" | awk 'NR == 2 { print; exit }'"
# Bug T3: BASHPID inside $(...) passed the lint (it is the PID of the subshell, gone once the value is used).
check bashpid-bad bashpid-subshell 'me=$(f "$BASHPID")'
check bashpid-good '' 'p=$BASHPID; me=$(f "$p")'
# Bug: a line the author kept on purpose, with its why above it, was a finding.
check optout '' '# lint-traps: the list holds one number, so it is JSON' 'jq -n --argjson ch "[${ch# }]" "\$ch"'

# Bug: a file that cannot be read looked like a pass.
rc=0; out=$(cd "$T" && bash "$HERE/lint-traps.sh" gone.sh 2>&1) || rc=$?
[ "$rc" = 2 ] && ok "a file that cannot be read exits 2" || no "gone.sh: exit $rc: $out"

echo "1..$n"; exit $bad
