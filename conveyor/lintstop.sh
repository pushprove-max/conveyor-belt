#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The Stop hook of a Claude card session (card-settings.json, run behind guardrun.sh) and, through agy/stop.sh, of an
# agy build, fix or rebase session: before the session ends, it runs
# the brief's lint command, named in <worktree>.briefs/lint.cmd (lintbrief(), lib/lint.sh; the worktree is
# CLAUDE_PROJECT_DIR), in the worktree. The session can write that file, so the hook runs no code from it: it accepts
# only the one line lintbrief() writes, `bash <this engine's folder>/conveyor.sh lint`, and then runs this engine's own
# conveyor.sh lint; any other content is refused, naming the line, and no lint runs. Findings (the command's exit 1)
# keep the session going: exit 2, the command's output on stderr, which Claude Code gives the session. Anything else
# lets the session end, exit 0: a hook that already kept it going once (stop_hook_active), no lint.cmd, a refused
# lint.cmd, a pass, or an execution error (any other exit, or LINTSTOP_LIMIT seconds passed: under the hook's own
# 180 s time-out, so guardrun.sh counts no failure). The review gate's lint check then runs as its own rules say:
# a pass here with no finding at all, on the tree it then gets, stands there (<worktree>.lintstop, lintstopstands()).
# Usage: lintstop.sh < <the Stop hook's input JSON>
set -uo pipefail
here=.; [[ ${BASH_SOURCE[0]} != */* ]] || here=${BASH_SOURCE[0]%/*}; here=$(cd "$here" && pwd -P) || exit 0
limit=${LINTSTOP_LIMIT:-160}; [[ $limit =~ ^[1-9][0-9]*$ ]] || limit=160
in=$(cat)
[ "$(jq -r '.stop_hook_active // false' <<<"$in" 2>/dev/null)" != true ] || exit 0
dir=${CLAUDE_PROJECT_DIR:-$PWD} want="bash $here/conveyor.sh lint"
f=$dir.briefs/lint.cmd
[ -s "$f" ] || exit 0
n=0
while IFS= read -r l || [ -n "$l" ]; do
  n=$((n + 1))
  [ "$n" = 1 ] && [ "$l" = "$want" ] && continue
  printf 'conveyor: %s line %s is not `%s`, so no lint ran: %s\n' "$f" "$n" "$want" "${l:0:200}" >&2; exit 0
done < "$f"
o=$(mktemp) || exit 0
trap 'rm -f "$o"' EXIT
# The output goes to a file, not a pipe: a lint process that outlives the time-out cannot hold the hook open.
# A run that passes with no finding at all writes <worktree>.lintstop (lintreport()), which the review gate reads
# (lintstopstands()); any other end leaves none.
rm -f "$dir.lintstop"
(cd "$dir" && LINTSTOP_MARK=$dir.lintstop exec timeout --kill-after=5 "$limit" bash "$here/conveyor.sh" lint) < /dev/null > "$o" 2>&1; rc=$?
[ "$rc" = 0 ] || rm -f "$dir.lintstop"
[ "$rc" = 1 ] || exit 0
printf 'conveyor: the lint (%s) found findings. Fix each one, then end.\n%s\n' "$want" "$(cat "$o")" >&2
exit 2
