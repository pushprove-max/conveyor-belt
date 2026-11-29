# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh testaction debug <test file> <case> <cli>:<model>:<effort> [...]` (testaction(), lib/testaction.sh): 1 to
# TADEBUGMAX root-cause debuggers of one case of a test file of main, each a test action of its own, queued and started
# as a judge is (taask(), taqueue()): each takes a place of the TAMAX running test actions. Each record
# ($TESTACTS/<id>.json) is a session's (lib/testaction.sh) with action "debug", case, its own cli, model and effort,
# limit TADEBUGLIMIT (the seconds its session may run) and round (the id of the first debugger of the same ask). Each
# works in a detached worktree of its own of commit, main at the ask ($CARDS/testactions/<id>), which it may write, and
# nothing out of it but the temp folders (tadebugstart(), tadebugbox()), and runs the case alone through the run list (<worktree>.rerun, `fail<TAB><file><TAB><case>`, read
# by the pack's test.fileCommand or by Conveyor's own runner, lib/filerun.sh) with <worktree>.run, which its brief
# (TADEBUG) names. Its report is <id>.txt; <id>.diff is its worktree's diff against commit, kept before the worktree
# is removed (tadebugkeep(), from tarun()); a diff that cannot be kept fails the debugger, and its worktree is left.
# A debugger past TADEBUGMAX, a path that is no test file of main, a case the file does not define at that commit by its
# whole name, or a file whose cases cannot be read (casenames(), lib/speedproof.sh), or a debugger that names no CLI a writable session runs on (claude or codex: the
# OpenCode agent of a test action reads only, ocrun()), an effort that CLI does not take (EFFORTS) or a CLI this host
# does not have (seatready()) is refused (exit 2) before any record is written: nothing starts. Sourced by
# commands/testaction.sh, whose queue (tastart()) starts a debugger.
TADEBUGMAX=3 TADEBUGLIMIT=2700
TADEBUG="You are one root-cause debugger of one test case of this project: the case below fails in some runs, or in all of them. Find the root cause of its failures, with evidence: a path:line of the code, or the output of a run. Do not guess: a cause you cannot show is no cause. Run the case alone with the command below (it runs this one case of the file and no other), as many times as it takes to see it fail, and count the runs and the failures. Then make the smallest fix that keeps every check: loosen no assertion, raise no time limit, and skip or remove no case. Say whether the fault is in the test or in the engine (the code the test checks). Then run the case alone 10 times in a row with your fix, and count the passes. Work in this checkout alone: change no file outside it, and file no issue.
Write your report in at most 80 lines, with these headings, in this order, each on a line of its own:
Cause: the root cause, in a few sentences.
Evidence: one path:line a line, each with what that line shows.
Fault: test or engine.
Runs: before: <n> of <m> failed; after: <n> of 10 passed.
Fix: your change, as a diff."
tadebug() { # <test file> <case> <cli>:<model>:<effort>...
  local f=${1:-} c=${2:-} sha b g x s cli model effort out id round='' rs=() ids=() rc=0
  [ $# -ge 3 ] || { echo "usage: conveyor.sh testaction debug <test file> <case> <cli>:<model>:<effort> [...], 1 to $TADEBUGMAX debuggers" >&2; return 2; }
  shift 2
  [ $# -le "$TADEBUGMAX" ] || { echo "conveyor: a debug run has 1 to $TADEBUGMAX debuggers, not $#; no session started" >&2; return 2; }
  # A path of a test file as main has it now (sha, the commit each debugger works on), as tafile() takes one.
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null)
  [[ -n $sha && -n $f && $f != /* && /$f/ != */../* && /$f/ != */./* && $f != *[$'\t\n']* ]] && { [[ ${f##*/} =~ \.(test|spec)\. ]] || patterntest "$f"; } \
    && [ "$(git -C "$MAIN" cat-file -t "$sha:$f" 2>/dev/null)" = blob ] \
    || { echo "conveyor: $f is not a test file of $BRANCH; no session started" >&2; return 2; }
  # The case as the file defines it at sha, by its whole name (casenames() of a copy of the file, by its own name, in a
  # new folder): the name a runner takes, t_x() as x, test('x') or a Python def test_x as x. A part of a name is no
  # case: the runner would run none (casesgone() takes one as held). A tab or a line break would break the run list's line.
  [[ -n $c && $c != *[$'\t\n\r']* ]] && b=$(mktemp -d) \
    && { git -C "$MAIN" show "$sha:$f" > "$b/${f##*/}" && g=$(casenames "$b" "${f##*/}"); x=$?; rm -rf "$b"; [ "$x" = 0 ]; } \
    || { echo "conveyor: the cases of $f on $BRANCH cannot be read; no session started" >&2; return 2; }
  sed -E -e 's/^t_//' -e 's/^[[:space:]]*(async[[:space:]]+)?def[[:space:]]+([A-Za-z0-9_]+).*/\2/' -e 's/^"(.*)"$/\1/' -e "s/^'(.*)'\$/\\1/" -e 's/^`(.*)`$/\1/' <<<"$g" | grep -qxF -- "$c" \
    || { echo "conveyor: $f has no case \"$c\" on $BRANCH; no session started" >&2; return 2; }
  for s; do
    [[ $s =~ ^([a-z]+):([^[:space:]]+):([a-z]+)$ ]] || { echo "conveyor: \"$s\" is no debugger: give each as <cli>:<model>:<effort>; no session started" >&2; return 2; }
    cli=${BASH_REMATCH[1]} model=${BASH_REMATCH[2]} effort=${BASH_REMATCH[3]}
    [[ $cli = claude || $cli = codex ]] || { echo "conveyor: a debugger runs on claude or codex, not $cli; no session started" >&2; return 2; }
    jq -e --arg c "$cli" --arg e "$effort" '.[$c] | index($e)' <<<"$EFFORTS" > /dev/null \
      || { echo "conveyor: $cli takes the effort $(jq -r --arg c "$cli" '.[$c] | join(", ")' <<<"$EFFORTS"), not $effort; no session started" >&2; return 2; }
    out=$(seatready debugger "$(jq -cn --arg m "$model" --arg a "$cli" '{model: $m, agent: $a}')") || { echo "conveyor: $out; no session started" >&2; return 2; }
    [ "$cli" != codex ] || model=$(codexmodel "$model") || { echo "conveyor: $model; no session started" >&2; return 2; }
    rs+=("$(jq -cn --arg c "$cli" --arg m "$model" --arg e "$effort" '{cli: $c, model: $m, effort: $e}')")
  done
  mkdir -p "$TESTACTS" || { echo "conveyor: the test actions' folder could not be made; no session started" >&2; return 1; }
  # Each record is written before any is asked for, so each has the round and the queue starts them in order.
  for s in "${rs[@]}"; do
    id=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n'); round=${round:-$id}
    taput "$TESTACTS/$id.json" "$(jq -c --arg id "$id" --arg f "$f" --arg k "$c" --arg p "$REPO" --arg t "$(clock)" --argjson l "$TADEBUGLIMIT" --argjson q "${EPOCHREALTIME/[.,]/}" \
      --arg h "$sha" --arg rd "$round" '{id: $id, action: "debug", file: $f, case: $k, project: $p, commit: $h, round: $rd, start: $t, end: null, state: "queued", asked: $q} + . + {limit: $l, verdict: null}' <<<"$s")" \
      || { echo "conveyor: the record of a debugger could not be written; ${#ids[@]} of them are queued" >&2; return 1; }
    ids+=("$id")
  done
  for id in "${ids[@]}"; do taask "$id" || rc=1; done
  return "$rc"
}
# A queued debugger <id> started (tastart(), which holds the queue's lock and waits for its runner's record): its
# worktree of commit, writable, with the main checkout's dependencies (deps()); its run list and the script that runs
# the case alone with it (the pack's test.fileCommand, else Conveyor's own runner: ownrunner()), beside the worktree;
# then its session (tarun()). One that cannot start is failed, with the reason (tafail()).
tadebugstart() { # <id> <the record, running> <worktree>
  local f=$TESTACTS/$1 wt=$3 sha t c cmd='' out p
  jqget "$2" commit sha file t case c || { tafail "$1" "the record of the debugger could not be read"; return; }
  out=$({ git -C "$MAIN" worktree add -q --detach "$wt" "$sha" && deps "$wt"; } 2>&1 < /dev/null) \
    || { tadrop "$wt"; tafail "$1" "the copy of $BRANCH the debugger works in could not be made: ${out:0:300}"; return; }
  { packget test.fileCommand cmd && { [ -n "$cmd" ] || cmd=$(ownrunner "$wt" "$t"); }; } 2>/dev/null \
    || { tadrop "$wt"; tafail "$1" "no command runs $t alone: ${cmd:0:300}"; return; }
  printf 'fail\t%s\t%s\n' "$t" "$c" > "$wt.rerun" && printf '#!/usr/bin/env bash\ncd %q || exit 1\nexport CONVEYOR_TEST_RERUN=%q\n%s %q\n' "$wt" "$wt.rerun" "$cmd" "$t" > "$wt.run" \
    || { tadrop "$wt"; rm -f "$wt.rerun" "$wt.run"; tafail "$1" "the run list of the case could not be written"; return; }
  p=$TADEBUG$'\n\n'"Test file: $t"$'\n'"Case: $c"$'\n'"Run the case alone: bash $(printf %q "$wt.run")"
  # The session's runner holds no descriptor of this process's (nor the queue's lock), as a judge's (tastart()).
  ( trap - TERM; trap '' HUP; exec {LOGFD}>&- && exec {LOGFD}>&2; tarun "$2" "$wt" "$p" ) >> "$f.err" 2>&1 < /dev/null 8>&- {TALOCK}>&- &
}
# The settings a Claude debugger runs with (tarun(), --settings): its Bash commands in Claude Code's sandbox, which
# writes only in its working folder, the worktree, and in /tmp and $TMPDIR, where a test run writes its scratch files;
# no command out of it; and no start at all when the sandbox cannot start. The worktree is a linked one, and Claude
# Code's sandbox lets a linked worktree's commands write the main checkout's shared Git folder (its refs, its index):
# that folder is denied (denyWrite), so a debugger cannot move a branch of main. With no Git folder to deny it fails,
# and the session does not start. Its edits are accepted in the worktree alone
# (--permission-mode acceptEdits): one out of it asks, and a session with no one to answer is refused it. A Codex
# debugger's sandbox (workspace-write) holds it in the same places.
tadebugbox() {
  local g
  g=$(git -C "$MAIN" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && [ -n "$g" ] || return 1
  jq -cn --arg t "${TMPDIR:-/tmp}" --arg g "$g" '{sandbox: {enabled: true, failIfUnavailable: true, autoAllowBashIfSandboxed: true,
    allowUnsandboxedCommands: false, filesystem: {allowWrite: (["/tmp", $t] | unique), denyWrite: [$g]}}}'
}
# A debugger's end (tarun(), before its worktree is removed): <id>.diff, the worktree's diff against <commit>, new files
# and all; its run list and script go. A diff that cannot be kept (a full disk) fails, printing the reason as a JSON
# string: tarun() then fails the debugger with it and keeps the worktree, the one copy of its fix.
tadebugkeep() { # <worktree> <the action's path, $TESTACTS/<id>> <commit>
  rm -f "$1.run" "$1.rerun"
  { git -C "$1" add -A && git -C "$1" diff --cached "$3" > "$2.diff.new" && mv -f "$2.diff.new" "$2.diff"; } 2>/dev/null && return 0
  rm -f "$2.diff.new" 2>/dev/null; echo "conveyor: the diff of the debugger's worktree could not be kept" >&2
  jq -cn --arg r "its diff could not be kept: its worktree $1 is left as it was" '$r'; return 1
}
