# SPDX-License-Identifier: Apache-2.0
# The time limit of the first pass of the Board's full run (fullrun(), lib/fulltest.sh), given to its run as
# TEST_TIMEOUT in place of the card's testTimeout: a full run runs every file, which takes longer than a limit sized
# for a card's test step; what a pass stopped at its limit records (fullcut()); and the judge of a pass that ended by
# itself, each failed case under its own file (fullown()). Sourced by lib/fulltest.sh;
# release-prep's relsuite() uses its fullwall(). A release's suite run (release-prep's relsuite()) keeps its own.
# fulllimit: 2 times the wall seconds of the last whole run on record in $SUITERUNS (suiterec(), lib/testlist.sh: a line
# whose wall is a whole number; a run of some files only has wall null and is none), at least FULL_LIMIT_MIN; with no
# such line (no file, an empty one, none with a wall), FULL_LIMIT_NONE. A line that is not a JSON object is skipped.
# A full run's line (how full) is no whole run when the first run line of $FULLTEST (fullline(): kind run) on its sha
# at or after its time ended 124 or over: a pass stopped at its limit that a run before #2719 recorded with a wall
# (fullwall()). Bug: that line stayed the last whole run, so each next pass had twice its part's time and was cut too.
FULL_LIMIT_MIN=3600 FULL_LIMIT_NONE=14400
fulllimit() {
  local w
  w=$(jq -Rnr --slurpfile f <(jq -cR 'fromjson? | objects | select(.kind == "run")' "$FULLTEST" 2>/dev/null) '[inputs | fromjson? | objects
      | select(.wall | type == "number" and . >= 0 and . == floor) | . as $r
      | select(($r.how == "full" and ($r.time | type) == "string"
          and ([$f[] | select(.sha == $r.sha and (.time | type) == "string" and .time >= $r.time)] | first | (.exit | type) == "number" and .exit >= 124)) | not)
      | .wall] | last // empty' "$SUITERUNS" 2>/dev/null) || w=''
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
# own, name}: a file that failed naming no case is one unit of case null, and a file that ran out of time and failed no
# case is one too; own is its test file, null for a case of no file (each list of cases gives it as file); name is the case's own under the suite's command (a case of no file), else "<file>: <case>". The
# units fulljudge() judges and fullcut() lists.
fullunits() {
  jq -c --arg cmd "$1" '(.files | map(.file)) as $fs
    | [(.files[] | .file as $f | if .cases == [] then {file: $f, case: null, line: (if .at then "the file failed naming no case (at \(.at))" else null end)}
         else .cases[] | {file: $f, case: .name, line} end),
       (.timeout.file // empty | select(IN($fs[]) | not) | {file: ., case: null, line: "it ran out of time"})]
    | unique_by([.file, .case])[] | . + {own: (if .file == $cmd or .file == "" then null else .file end)}
    | . + {name: (if .case == null then .file elif .own == null then .case else "\(.file): \(.case)" end)}' <<<"$2"
}
# fullcut <worktree> <command> <testfails() of the run> <limit>: what a full test pass stopped at its time limit (exit
# 124) records in place of the judge step (fullrun(), #2719), as {reason, notRun, cases}. The limit is the run's own,
# scaled by its load factor (<worktree>.limit, testonce()), else <limit>; the cases done and selected are the run's
# (suiteprog()). reason: "stopped at its time limit, <s> s, after <done> of <of> cases; <of - done> not run", and
# notRun is <of - done>; with no count of the cases selected, or one under the cases done, the cases not run are not
# known (notRun null). cases: each failed case as fulljudge() lists one, those its case records name too (fullrecs()), verdict "cut": no case runs alone and the
# suite does not run again. Bug (#2719): a pass cut at its limit was judged as a red run, and its judge ran the whole
# suite again for one case, while nothing said that about 2,250 cases had not run.
fullcut() {
  local s p f cu='' ct=''
  s=$(cat "$1.limit" 2>/dev/null); [[ $s =~ ^[0-9]{1,9}$ ]] || s=$4
  [ ! -r "$1.cores" ] || read -r cu ct < "$1.cores" || { cu=''; ct=''; }
  [[ $cu == 1 && $ct =~ ^[1-9][0-9]{0,8}$ && $ct -gt 1 ]] || ct=''
  p=$(suiteprog "$1" 2>/dev/null); jq -e objects <<<"$p" > /dev/null 2>&1 || p='{}' # its exit is not read: a mark folder the run made none of fails its find
  # The failed cases the run's case records name under files its output does not (fullrecs()): bug, a case file the
  # limit stopped after a case failed saved that case's record, not its output, and the cut listed no such case.
  f=$(fullrecs "$1" "$2" "$3") && [ -n "$f" ] || f=$3
  fullunits "$2" "$f" | jq -cs --argjson p "$p" --arg s "$s" --arg ct "$ct" '(($p.done | numbers) // 0) as $d | (($p.of | numbers | select(. >= $d)) // null) as $o
    | {reason: "stopped at its time limit, \($s) s, after \($d)\(if $o != null then " of \($o) cases; \($o - $d) not run" else " cases; the cases not run are not known" end)\(if $ct != "" then "; ran on 1 of \($ct) cores" else "" end)",
       notRun: (if $o != null then $o - $d else null end),
       cases: map({case: .name, file: .own, line, runs: [], verdict: "cut", why: "not run again: the pass was stopped at its time limit", issue: null, reused: false})}'
}
# fullunrun <worktree> <commit> <testfails() of the run>: the files that a red pass did not run, a JSON array, for Push
# anyway's record of them (pushskipfailed(), lib/pushanyway.sh): those it logged `-- notrun`. When it named a result for
# fewer files than it selected (its `TESTRUN files=N` lines), also each other file it was to run that it named no result
# for. Read before a failed case runs alone, which starts a new log folder.
fullunrun() {
  local r p all=''
  p=$(suiteprog "$1" 2>/dev/null) # its exit is not read, as in fullcut()
  jq -e objects <<<"$p" > /dev/null && r=$(suiteresults "$1") && all=$(testtracked "$MAIN" "$2") || return 1
  [ ! -s "$1.files" ] || all=$(grep -xF -f "$1.files" <<<"$all") || [ $? = 1 ] || return 1
  jq -cn --slurpfile r <(printf '%s' "$r") --slurpfile p <(printf '%s' "$p") --slurpfile f <(printf '%s' "$3") --rawfile all <(printf '%s' "$all") --arg runners "${SUITERUNNERS:-}" '
    def l: split("\n") | map(select(. != ""));
    ($f[0].notRun // []) + (if ($p[0].files.of // 0) > ($r[0] | length) then ($all | l) - ($runners | l) - ($r[0] | keys) else [] end) | unique'
}
# fullown <worktree> <commit> <command> <testfails() of the run>: the judge of a full test pass that ended by itself
# (fullrun()), as fulljudge() prints it. A failed case of no file (testfails() gives a run whose command wrote no file
# list, as .conveyor/test-full.sh writes test-full.log only once every file has ended, the command as its one file; a
# case no file has, the file "") is judged under the file its case's record names: a line {file, case, result: "fail"}
# in results/ of the run's log folder (tests/lib.sh run_case), read as testfails() reads them (RECJQ), of a file git
# lists at the commit tested. Each other one is listed, verdict unconfirmed, why "file not known", and does not run;
# so is the command's failure that names no case, unless a record names a file of the run.
# Bug (#2719): with no test-full.log, the judge ran its one failed case alone under the suite's command: the whole
# suite again, for one case. A file in FULLHELD (fullrun()) is not judged: fullheld() lists it.
fullown() {
  local f k
  f=$(fullrecs "$1" "$3" "$4" | jq -c --arg cmd "$3" --arg h "${FULLHELD:-}" '($h | split("\n") - [""]) as $h
    | .files |= map(select(.file | IN($h[]) | not)) | if .timeout.file | IN($h[]) then del(.timeout) else . end
    | .noFile = {files: [.files[] | select(.file == $cmd or .file == "")]}
    | .files |= map(select(.file != $cmd and .file != ""))') && [ -n "$f" ] || return 1
  k='[]'
  if jq -e '.files != [] or .timeout.file != null' <<<"$f" > /dev/null; then k=$(fulljudge "$1" "$2" "$3" "$(jq -c 'del(.noFile)' <<<"$f")") || return 1; fi
  fullunits "$3" "$(jq -c '.noFile' <<<"$f")" | jq -cs --slurpfile k <(printf '%s' "$k") '$k[0] + map({case: .name, file: .own, line, runs: [], verdict: "unconfirmed", why: "file not known: not run again", issue: null, reused: false})'
}
# fullnamed <worktree> <command> <testfails() of the run>: that record, with the files that the suite's output names as
# failed (suiteresults()) in place of the command, when it names no other file: a suite that writes no log per file.
fullnamed() {
  suiteresults "$1" | jq -c --arg cmd "$2" --slurpfile f <(printf '%s' "$3") '[to_entries[] | select(.value == "fail") | {file: .key, cases: []}] as $r
    | $f[0] | if $r != [] and all(.files[]; .file == $cmd or .file == "") then .files = $r else . end'
}
# fullheld <worktree> <command> <testfails() of the run>: the failed cases of the files in FULLHELD, as fulljudge() lists
# cases. A test.full that does not read CONVEYOR_SUITE_CACHED ran those files. None runs again or files an issue, and
# none holds the push.
fullheld() {
  local f
  f=$(fullrecs "$@" | jq -c --arg h "${FULLHELD:-}" '($h | split("\n") - [""]) as $h
    | .files |= map(select(.file | IN($h[]))) | if .timeout.file | IN($h[]) then . else del(.timeout) end') && [ -n "$f" ] || return 1
  fullunits "$2" "$f" | jq -cs 'map({case: .name, file: .own, line, runs: [], verdict: "unconfirmed", why: "Push anyway skipped this file: not run again", issue: null, reused: false})'
}
# fullrecs <worktree> <command> <testfails() of the run>: that record with each failed case a record of results/ names
# (as fullown() says) under its own file: a file the record has none of is added with those cases, and a case of no
# file (the command's, or "") that a record names leaves it; such an entry left with no case goes when any record
# named one. fullown() and fullcut() read it.
fullrecs() {
  jq -c --arg cmd "$2" --slurpfile rec <(cat "$1.testlog"/results/* 2>/dev/null | jq -cR 'fromjson? | objects') \
    --rawfile git <(git -C "$1" ls-files 2>/dev/null) "$RECJQ"'($git | split("\n") - [""]) as $git | [.files[].file] as $had
    | [$rec[] | select(.result == "fail" and (.file | type) == "string" and (.case | type) == "string" and IN(.file; $git[]) and (IN(.file; $had[]) | not))] as $fr
    | ([$fr[].file] | unique) as $new
    | .files += [$new[] | {file: ., cases: []}] | recs($fr; {files: $new}) | del(.oks)
    | .files |= map(if .file == $cmd or .file == "" then (.cases |= map(select(IN(.name; $fr[].case) | not)) | select(.cases != [] or $fr == [])) else . end)' <<<"$3"
}
