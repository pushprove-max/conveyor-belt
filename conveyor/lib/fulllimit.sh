# SPDX-License-Identifier: Apache-2.0
# The time limit of the first pass of the Board's full run (fullrun(), lib/fulltest.sh), given to its run as
# TEST_TIMEOUT in place of the card's testTimeout: a full run runs every file, which takes longer than a limit sized
# for a card's test step; and what a pass stopped at its limit records (fullcut()). Sourced by lib/fulltest.sh;
# release-prep's relsuite() uses its fullwall(). A release's suite run (release-prep's relsuite()) keeps its own.
# fulllimit: 2 times the wall seconds of the last whole run on record in $SUITERUNS (suiterec(), lib/testlist.sh: a line
# whose wall is a whole number; a run of some files only has wall null and is none), at least FULL_LIMIT_MIN; with no
# such line (no file, an empty one, none with a wall), FULL_LIMIT_NONE. A line that is not a JSON object is skipped.
FULL_LIMIT_MIN=3600 FULL_LIMIT_NONE=14400
fulllimit() {
  local w
  w=$(jq -Rnr '[inputs | fromjson? | objects | .wall | select(type == "number" and . >= 0 and . == floor)] | last // empty' "$SUITERUNS" 2>/dev/null) || w=''
  if [[ $w =~ ^[0-9]{1,9}$ ]]; then w=$((w * 2)); echo $((w < FULL_LIMIT_MIN ? FULL_LIMIT_MIN : w)); else echo "$FULL_LIMIT_NONE"; fi
}
# fullwall <start> <exit>: the wall seconds since <start> (an EPOCHSECONDS) of a run of every file that ended with
# <exit>, the wall suiterec() records for it (fullrun(); relsuite(), commands/release-prep.sh); nothing for a run
# stopped at its time limit (124, timeout's exit, testonce()) or by a signal (over 128). Bug (#2719): a pass stopped at
# its limit, cases unrun, was recorded as a whole run of that limit's seconds, and fulllimit() sized the next from it.
fullwall() {
  [[ $2 =~ ^[0-9]{1,3}$ ]] && [ "$2" -lt 124 ] && echo $((EPOCHSECONDS - $1))
  return 0
}
# fullunits <command> <testfails() of the run>: each failed case of the run, one JSON line each, {file, case, line,
# name}: a file that failed naming no case is one unit of case null, and a file that ran out of time and failed no
# case is one too; name is the case's own under the suite's command (a case of no file), else "<file>: <case>". The
# units fulljudge() judges and fullcut() lists.
fullunits() {
  jq -c --arg cmd "$1" '(.files | map(.file)) as $fs
    | [(.files[] | .file as $f | if .cases == [] then {file: $f, case: null, line: (if .at then "the file failed naming no case (at \(.at))" else null end)}
         else .cases[] | {file: $f, case: .name, line} end),
       (.timeout.file // empty | select(IN($fs[]) | not) | {file: ., case: null, line: "it ran out of time"})]
    | unique_by([.file, .case])[] | . + {name: (if .case == null then .file elif .file == $cmd or .file == "" then .case else "\(.file): \(.case)" end)}' <<<"$2"
}
# fullcut <worktree> <command> <testfails() of the run> <limit>: what a full test pass stopped at its time limit (exit
# 124) records in place of the judge step (fullrun(), #2719), as {reason, notRun, cases}. The limit is the run's own,
# scaled by its load factor (<worktree>.limit, testonce()), else <limit>; the cases done and selected are the run's
# (suiteprog()). reason: "stopped at its time limit, <s> s, after <done> of <of> cases; <of - done> not run", and
# notRun is <of - done>; with no count of the cases selected, or one under the cases done, the cases not run are not
# known (notRun null). cases: each failed case as fulljudge() lists one, verdict "cut": no case runs alone and the
# suite does not run again. Bug (#2719): a pass cut at its limit was judged as a red run, and its judge ran the whole
# suite again for one case, while nothing said that about 2,250 cases had not run.
fullcut() {
  local s p
  s=$(cat "$1.limit" 2>/dev/null); [[ $s =~ ^[0-9]{1,9}$ ]] || s=$4
  p=$(suiteprog "$1" 2>/dev/null); jq -e objects <<<"$p" > /dev/null 2>&1 || p='{}' # its exit is not read: a mark folder the run made none of fails its find
  fullunits "$2" "$3" | jq -cs --argjson p "$p" --arg s "$s" '(($p.done | numbers) // 0) as $d | (($p.of | numbers | select(. >= $d)) // null) as $o
    | {reason: "stopped at its time limit, \($s) s, after \($d)\(if $o != null then " of \($o) cases; \($o - $d) not run" else " cases; the cases not run are not known" end)",
       notRun: (if $o != null then $o - $d else null end),
       cases: map({case: .name, line, runs: [], together: false, verdict: "cut", why: "not run again: the pass was stopped at its time limit", issue: null, reused: false})}'
}
