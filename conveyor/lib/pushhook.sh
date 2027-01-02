# SPDX-License-Identifier: Apache-2.0
# Pre-push hook output readers and retry helper, split from lib/pushrun.sh.
# Sourced by lib/pushrun.sh.
# The test files a failed pre-push hook names as failing (hookalone()), one a line: each test file of <commit>
# (testtracked(), lib/issues.sh) that a line of the hook's output names, whole or after a /, on a line that says it
# failed (FAIL, failed, ✖ or "not ok"). None when the hook says a check FAILED (its words "FAILED <name>", the check a
# push line names) that is not one of those files (a pytest node id, file::case, is its file): the hook failed for
# more than these files, so running them alone cannot clear it. A name in brackets is a check too ("FAILED
# (fast-checks)"), but not a count, which holds "=", as Python's unittest ends a failed run ("FAILED (failures=1)").
hookfiles() { # <commit> <the hook's output>
  local fs
  fs=$(testtracked "$MAIN" "$1") && [ -n "$fs" ] || return 0
  printf '%s' "$2" | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\000\r' | jq -rRs --arg fs "$fs" '
    def esc: gsub("(?<c>[][.+*?()|{}^$\\\\])"; "\\\(.c)");
    split("\n") as $o | [$fs | split("\n")[] | select(. != "")] as $fs
    # Each failure line takes the longest paths first, and the text of a path it names is then no other path: the
    # end of lib/a.test.sh is not the file a.test.sh too.
    | [$o[] | select(test("FAIL|failed|✖|not ok")) as $l
        | reduce ($fs | sort_by(-length) | .[]) as $f ({l: $l, hit: []};
            ("(?<a>^|[^A-Za-z0-9_.-])" + ($f | esc) + "(?<b>$|[^A-Za-z0-9_/-])") as $re
            | if .l | test($re) then .hit += [$f] | .l |= gsub($re; "\(.a)\u0000\(.b)") else . end) | .hit[]] | unique as $hit
    | [$o | join("\n") | scan("(?:^|[^A-Za-z0-9_])FAILED:?[ \t]+(\\([^()=\\n]+\\)|[^\\s(]\\S*)") | .[0] | sub("^\\((?<n>.*)\\)$"; "\(.n)") | sub("::.*$"; "") | sub("[:,.]$"; "")] as $checks
    | if $hit != [] and all($checks[]; . as $c | any($hit[]; . == $c or ($c | endswith("/" + .)))) then $hit[] else empty end'
}
# The excerpt of a failed pre-push hook's output that a push block shows (pushone(), lib/push.sh), colour codes out:
# the output of each file the hook's runner ended failed (`-- FAIL <file>` or `-- timeout <file>`), read from under its
# `== <file>` line as a card's Test step reads a failed file's (failout(), lib/failat.sh: its last 30 lines, at most
# 1500 characters), each after its `== <file>` line; so files that passed after it are not in it. When no failed file
# has such lines (a hook whose runner prints no `== <file>` lines), the end of the whole output: its last 40 lines.
# Either way, at most its last 2000 characters; nothing for an output with none.
hookexcerpt() { # <the hook's output>
  local o j
  o=$(printf '%s\n' "$1" | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\000\r')
  j=$(jq -cRn '[inputs] as $l | {all: ([$l[] | capture("^== (?<f>.*\\S)\\s*$").f] | unique),
    failed: ([$l[] | capture("^-- (FAIL|timeout) (?<f>.*\\S)\\s*$").f] | unique)}' <<<"$o") || j='{"all":[],"failed":[]}'
  failexcerpt "$o" "$j"
}
# The excerpt of <output> (colour codes out) that a push block shows for its failed test files: {all, failed} names
# the files the output has a `== <file>` line of and those that failed. As hookexcerpt() says: each failed file's
# output under its `== <file>` line (failout()), else the output's last 40 lines; its last 2000 characters at most.
# The run before a push (pushtests()) gives its own log's, its failed files known.
failexcerpt() { # <output> <{all, failed} json>
  local x=''
  if [ "$(jq '.failed | length' <<<"$2")" != 0 ]; then
    x=$(failout <(printf '%s\n' "$1") "$(jq -c '{files: [.failed[] | {file: ., cases: []}]}' <<<"$2")" "$(jq -c '{files: .all}' <<<"$2")" 2>/dev/null \
      | jq -r '[.files[] | select(.output) | "== \(.file)\n\(.output)"] | join("\n")' 2>/dev/null) || x=''
  fi
  [ -n "$x" ] || x=$(tail -n 40 <<<"$1")
  jq -rRs 'sub("\\s+$"; "") | .[-2000:]' <<<"$x"
}
# Did a failed pre-push hook end at its own time budget, with no check failed on its own (pushone(), lib/push.sh)?
# Yes when its output has an over-budget line (`<name>: over budget: killed at <n>s`), or the hook exited 124 (its
# timeout exit, hookcode() of <trace2 event file>), and each check the output names failed (`FAILED <name>` or
# `RED <name>`, not a count such as `FAILED (failures=1)`) is the one named on the last line with text before that
# over-budget line (else before the output's end): the check the kill stopped, which some hooks print as failed. A
# second check named failed failed on its own: no.
hooktimedout() { # <trace2 event file> <the hook's output>
  local c
  c=$(hookcode "$1") || c=''
  printf '%s' "$2" | sed 's/\x1b\[[0-9;]*m//g' | tr -d '\000\r' | jq -Rse --arg c "$c" "$HOOKKILLJQ"'
    split("\n") as $o
    | (($o | overat) != null or $c == "124") and (($o | killed) as $x | all($o[] | names[]; . == $x))' >/dev/null 2>&1
}
# jq definitions on a hook's output (hooktimedout(), hookcheck()): names, the checks a line names failed; overat, of
# the output's lines, the index of the over-budget line, or null; killed, the check the kill stopped (the last name on
# the last line with text before that line, else before the output's end).
HOOKKILLJQ='def names: [scan("(?:^|[^A-Za-z0-9_])(?:FAILED|RED):?[ \t]+(\\S+)")[0] | select(test("=") | not)];
  def overat: [to_entries[] | select(.value | test("(^|: )over budget: killed at [0-9]+s")) | .key] | first;
  def killed: . as $o | overat as $b | $o[:($b // ($o | length))] | map(select(test("\\S"))) | last // "" | names | last;'
# The check a failed pre-push hook names, for pushone()'s push line and its fix card (pushred(), lib/mainred.sh): the
# last `FAILED <name>` of the end of <the hook's output>, but the check its time budget killed when it ended at that
# budget (killed, as hooktimedout() reads it): that one did not fail on its own. Else the pre-push hook. Bug: when a
# check failed on its own and the budget then killed another, the killed one got the fix card. The name is whole: a
# record that shows it cuts it to 100 characters, and pushred() keeps the whole one, to tell two long paths apart.
hookcheck() { # <trace2 event file> <the hook's output>
  local c
  c=$(hookcode "$1") || c=''
  tail -c 20000 <<<"$2" | tr -d '\000' | jq -Rrs --arg c "$c" "$HOOKKILLJQ"'split("\n") as $o
    | (if ($o | overat) != null or $c == "124" then $o | killed else null end) as $k
    | [scan("(?:^|[^A-Za-z0-9_])FAILED:?[ \t]+(\\S+)")[0] | select(. != $k)] | last // "the pre-push hook"'
}
# Why a push that git ended with <exit> failed, for pushone() (lib/push.sh; docs/cards.md, Push), in its a and tmo:
# check when the pre-push hook exited non-zero, not for git push's own time limit (124, or 137 for its kill); else
# transport. A hook that ended at its own time budget with no check failed on its own (hooktimedout()) gave no
# check's result: transport, with tmo true (the push line's timedOut), so it names no check, gets no fix card and is
# tried again after the pack's pushRetry time.
# shellcheck disable=SC2034 # tmo is pushone()'s, read there
pushkind() { # <exit> <trace2 event file> <the hook's output>
  a=transport tmo=false
  [ "$1" = 124 ] || [ "$1" = 137 ] || ! hookfailed "$2" || a=check
  [ $a != check ] || ! hooktimedout "$2" "$3" || { a=transport; tmo=true; }
}
# Each test file a failed pre-push hook names (hookfiles()) run again alone, once, on <commit>, as the run before the
# push runs one (pushfile(); in a worktree of the commit, $CARDS/pushhook, its output in $CARDS/pushhook.log, on one
# test slot). The push record names them as failed, then at stage retry as they run (pushupdate()). Prints the files,
# one a line, when every one passed alone. Fails when the hook names none (printing nothing), and when a file failed
# alone too or the worktree or the slots could not be had (printing why).
hookalone() { # <commit> <the hook's output>
  local wt=$CARDS/pushhook fs=() f bad=()
  mapfile -t fs < <(hookfiles "$1" "$2" | grep -vxF -f <(printf '%s\n' "${skipheld:-}")) # skipheld: pushone()'s, which do not run
  [ ${#fs[@]} != 0 ] || return 1
  f=$(printf '%s\n' "${fs[@]}")
  pushprog "$f" "$f" "$f" ''
  rm -f "$wt.log"
  pushwt "$wt" "$1" && slot_pool || { pushwt "$wt"; echo "the test files the pre-push hook named could not be run alone: their worktree or the test slots could not be had"; return 1; }
  echo "conveyor: the pre-push hook of ${1:0:12} failed naming ${#fs[@]} test file(s); each runs alone, once" >&2
  [ -n "$SLOT_HOME" ] || until slot_try || slot_wait; do :; done
  for f in "${fs[@]}"; do
    pushupdate retry "$f"
    if pushfile "$wt" "$f"; then pushupdate retry '' passed
    else
      bad+=("$f")
      pushupdate retry '' failed
    fi
  done
  [ -n "$SLOT_HOME" ] || slot_free
  pushwt "$wt"
  [ ${#bad[@]} = 0 ] || { echo "the pre-push hook named $(printf '%s, ' "${bad[@]}" | sed 's/, $//'), which fails alone too (its output: $wt.log)"; return 1; }
  printf '%s\n' "${fs[@]}"
}
