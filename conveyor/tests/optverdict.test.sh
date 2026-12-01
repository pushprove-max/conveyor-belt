#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the check of an Optimize card (speedproof.sh optproof(), speedproof()) follows the judge's verdict in its issue and
# holds the file to its run on main's code in the same step (#1864); with no CPU seconds from that run, to the median of
# the recent runs the issue lists, not to its old median on record (#591).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/bugproof.sh"

# The body the Board writes for an Optimize issue of f.test.sh (draftIssue()): an old median of 4 CPU s, last runs of
# 20, 24 and 22 CPU s (their median 22; the runs of $OVRUNS, if set), the judge's verdict <verdict>, and a CAUSE line
# for its flaky case relstop.
ovissue() { # <verdict>
  jq -cn --arg v "$1" --arg r "${OVRUNS:-20.0 CPU s (card #346), 24.0 CPU s (card #352), 22.0 CPU s (whole suite, passed)}" '{number: 7, title: "Optimize the test file f.test.sh", body: ([
    "Optimize this test file: speed it up, split it, merge it into another test file, or delete it. Keep what it tests.", "",
    "What the Board measured:", "- CPU s in its last run: 20.0", "- Median of its runs: 4.0 CPU s (+400% against its median)",
    "- Last runs, newest first: \($r)", "",
    "The judge'"'"'s verdict (2026-11-18T00:00:00Z, claude · a-model · medium): \($v).", "", "The end of its text:",
    "CAUSE: relstop | timing | the case sleeps a fixed time and races the stop", "", "VERDICT: \($v)"] | join("\n"))}'
}
# speedproof.sh optproof() called as card() calls it, on card c7 of the issue ovissue() writes for <verdict>, whose change runs
# <change> in its worktree on main, where f.test.sh (`echo slow`) has a median of 4 CPU s on record (whole-suite runs of
# 3, 4 and 5) and g.test.sh one of 2. The build's reply is <reply>. Each run under cards/mainrun/ names the case relstop of each file its list
# names as passed and times it at <cpu> CPU s (at N for a file, as it is in that run, with a line `# cpu N`; the run fails at a file with a line `# fail`),
# noting the file in $STUB/mainran. A run on main's code, with no change staged, times only a file with a `# cpu N`
# line: with none, speedproof()'s run of f.test.sh on main gives no CPU seconds, and the file is held to its recent runs. Main also has each <file> <content>
# pair given. The issue's body ends with the lines of $OVLINES, if set. The check's exit is in $RC and the first line
# of what the review is shown in $WHY.
ovrun() { # <verdict> <change> <cpu> <reply> [<file> <content>]...
  local c
  setup '[]'
  for c in 3 4 5; do
    jq -cn --argjson c "$c" '{time: "2026-11-01T00:00:00Z", how: "full", sha: "abc", files: {"f.test.sh": {result: "ok", sec: $c, cpu: $c},
      "g.test.sh": {result: "ok", sec: 2, cpu: 2}}}' >> "$ST/suiteruns.jsonl"
  done
  echo "$3" > "$STUB/cpu"
  cat > "$STUB/mainrun-cmd" <<'EOF'
while IFS=$'\t' read -r k f; do
  [ "$k" = fail ] || continue; echo "$f" >> "$STUB/mainran"
  c=$(sed -n 's/^# cpu //p' "$f" 2>/dev/null | tail -n 1)
  printf '== %s\nok relstop\n-- ok %s\n' "$f" "$f"
  # On main's code (nothing staged) a file with no `# cpu N` line gives no CPU seconds.
  [ -z "$c" ] && git diff --cached --quiet HEAD || printf 'TESTRUN sec\t%s\t1\t%s\n' "$f" "${c:-$(cat "$STUB/cpu")}" >> "$CONVEYOR_TEST_LOG/r"
  ! grep -qx '# fail' "$f" 2>/dev/null || exit 1
done < "$CONVEYOR_TEST_RERUN"
EOF
  fx_wt "$2" f.test.sh 'echo slow' "${@:5}"
  jq -cn --arg r "$4" '{type: "result", result: $r}' > "$FXWT.out"
  # shellcheck disable=SC2034 # read by the commands fx_in runs
  ISSUE=$(ovissue "$1" | jq -c --arg l "${OVLINES:-}" 'if $l == "" then . else .body += "\n" + $l end')
  fx_in 'optproof c7 "$FXWT" "$ISSUE" f.test.sh'
}
FIXED='Done.
STABILISED: `relstop` | a fixed sleep raced the stop | the case now waits for the exit file the stop writes'

# D1. Bug it catches (#572, #574): a "speed up" card that cut its file from 20-24 CPU s to 15 was blocked against an
# old median of 4 CPU s on record. The recent runs the issue lists (median 22) are the bar: it passes, and the review
# is shown that figure.
t_optrecent() {
  ovrun 'speed up' 'echo fast > f.test.sh' 15 'Done.'
  [ "$RC" = 0 ] || fail "a speed up card below its recent runs was blocked against its old median: $WHY $(cat "$T/$CASE/run.out")"
  grep -qF 'it passed in 15 CPU s, lower than the median of its recent runs, 22 CPU s.' "$FXWT.unfixed" || fail "the review is not shown the recent figure: $(cat "$FXWT.unfixed")"
  [ "$(st 'select(.step == "bugproof") | "\(.result) \(.speed.before) \(.speed.after)"')" = 'ok 22 15' ] || fail "the bugproof line: $(st 'select(.step == "bugproof")')"
}

# The recent runs of a noisy file, newest first: 74, 126, 81 and 88 CPU s (their median 84.5, the slowest 126).
NOISY='74.0 CPU s (card #1), 126.0 CPU s (card #2), 81.0 CPU s (card #3), 88.0 CPU s (whole suite, passed)'
# #1140 D1. Bug it catches: one run of an "indirect" card's file, taken while other cards run, decided the check, so a
# rewrite whose run (100 CPU s) is over the median of its recent runs (84.5) but inside their spread (up to 126) was
# blocked as not faster. It passes, and the review is told it passed inside the spread, not below the median.
t_optspread() {
  OVRUNS=$NOISY ovrun indirect 'echo direct > f.test.sh' 100 'Done.'
  [ "$RC" = 0 ] || fail "an indirect card whose run is inside the spread of its recent runs was blocked: $WHY $(cat "$T/$CASE/run.out")"
  grep -qF 'it passed in 100 CPU s, not lower than the median of its recent runs, 84.5 CPU s, but lower than the slowest of those runs, 126 CPU s: inside their spread.' "$FXWT.unfixed" \
    || fail "the review is not told the run passed inside the spread: $(cat "$FXWT.unfixed")"
  [ "$(st 'select(.step == "bugproof") | "\(.result) \(.speed.before) \(.speed.after)"')" = 'ok 84.5 100' ] || fail "the bugproof line: $(st 'select(.step == "bugproof")')"
}

# #1140 D2. Bug it catches: the spread lets through a rewrite that is slower than every recent run (130 CPU s against
# 74 to 126). It is still blocked, with the reason of the median.
t_optspreadslow() {
  OVRUNS=$NOISY ovrun indirect 'echo direct > f.test.sh' 130 'Done.'
  [ "$RC" != 0 ] && [ "$WHY" = 'the file is not faster than the median of its recent runs (84.5 CPU s), as the verdict indirect asks: 130 CPU s now (its run on main'"'"'s code in the same step gave no CPU seconds)' ] \
    || fail "an indirect card slower than every recent run was not blocked as not faster: exit $RC, $WHY"
}

# D2. Bug it catches (#568): a "stabilise" card whose file costs what its recent runs cost was blocked as "not faster".
# Its reply names the cause of relstop and how the change removes it, the case passes and the file takes 22 CPU s, the
# median of its recent runs: it passes, and the review is shown the reply's line to check against the code. The
# build's brief asks for that line, names the recent figure and tells the build to add or remove no other test file
# (#613), or a build that merges one in follows the brief and is blocked.
t_optstable() {
  ovrun stabilise 'echo steady > f.test.sh' 22 "$FIXED"
  [ "$RC" = 0 ] || fail "a stabilise card as dear as its recent runs, with its cause named, was blocked: $WHY"
  grep -qxF -- '- relstop | a fixed sleep raced the stop | the case now waits for the exit file the stop writes' "$FXWT.unfixed" \
    && grep -qF 'Check each against the code' "$FXWT.unfixed" || fail "the review is not given the reply's causes to check: $(cat "$FXWT.unfixed")"
  fx_in 'speedbrief c7 "$FXWT" f.test.sh "$ISSUE"'
  grep -qxF 'The test file f.test.sh used 22 CPU s in its recent runs (the median of those this issue lists).' "$T/$CASE/run.out" \
    && grep -qF 'The verdict of this issue is stabilise. The change keeps the file, adds or removes no other test file,' "$T/$CASE/run.out" && grep -qF 'STABILISED: <case> | <its cause' "$T/$CASE/run.out" \
    || fail "the build's brief does not give the recent figure, keep the other test files (#613) or ask for the STABILISED lines: $(cat "$T/$CASE/run.out")"
  # #1864: a brief that holds the build to the recent figure sends it after a target main itself does not meet.
  grep -qF "must not make it cost more than 1.10 times what it costs on main's code, run alone in the same step of the check" "$T/$CASE/run.out" \
    || fail "the stabilise brief does not compare the file with main's cost in the same step: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the check again after a fix round (cardreview()) read the fix's reply, which replaces the build's
# in <worktree>.out, so a stabilise card whose fix named no cause was blocked. The build's STABILISED line still holds,
# until a later fix names its case again.
t_optstablefix() {
  ovrun stabilise 'echo steady > f.test.sh' 22 "$FIXED"
  jq -cn '{type: "result", result: "Fixed E1."}' > "$FXWT.out"; (cd "$FXWT" && echo steadier > f.test.sh) || fail "the fix could not change the file"
  fx_in 'optproof c7 "$FXWT" "$ISSUE" f.test.sh'
  [ "$RC" = 0 ] && grep -qxF -- '- relstop | a fixed sleep raced the stop | the case now waits for the exit file the stop writes' "$FXWT.unfixed" \
    || fail "a stabilise card's check after a fix lost the build's cause: exit $RC, $(cat "$FXWT.unfixed")"
  # Bug it catches: a second fix that names a new cause for relstop left the build's line too, so the review was asked
  # to check a cause the code no longer has. The fix's line alone is shown.
  jq -cn '{type: "result", result: "Fixed E2.\nSTABILISED: relstop | a fixed sleep raced the stop | the case now waits on flock"}' > "$FXWT.out"
  fx_in 'optproof c7 "$FXWT" "$ISSUE" f.test.sh'
  [ "$RC" = 0 ] && [ "$(grep -c '^- relstop |' "$FXWT.unfixed")" = 1 ] && grep -qxF -- '- relstop | a fixed sleep raced the stop | the case now waits on flock' "$FXWT.unfixed" \
    || fail "a fix's new cause for relstop did not replace the build's: exit $RC, $(cat "$FXWT.unfixed")"
}

# Bug it catches: before a later review, a stabilise card's check ran again only when its tree changed (cardreview()),
# so a fix that corrected its STABILISED line alone, the tree as it was, left the build's line in the review's brief.
# rechecked() is asked as cardreview() asks it, pt and ps as cardbuild() leaves them: not again for a fix whose reply
# names no line (exit 4), again for one that names a new cause (exit 5), and never on reply lines for a pk card (exit 6).
# Bug it catches too: a fix that repeated one of two lines as it was put it first, and that order read as a new line (exit 7).
t_optstablerecheck() {
  ovrun stabilise 'echo steady > f.test.sh' 22 "$FIXED"
  fx_in 'pt=$(git -C "$FXWT" add -A && git -C "$FXWT" write-tree) && ps=$(stabilised "$FXWT") || exit 3
    jq -cn "{type: \"result\", result: \"Fixed E1.\"}" > "$FXWT.out"; ! rechecked "$FXWT" "$pt" "" "$ps" || exit 4
    jq -cn "{type: \"result\", result: \"Fixed E2.\nSTABILISED: relstop | a fixed sleep raced the stop | the case now waits on flock\"}" > "$FXWT.out"
    ! rechecked "$FXWT" "$pt" WAITFIX "$ps" || exit 6; rechecked "$FXWT" "$pt" "" "$ps" || exit 5
    jq -cn "{type: \"result\", result: \"Fixed E3.\nSTABILISED: zstop | a lock raced | it waits\nSTABILISED: relstop | a fixed sleep raced the stop | the case now waits on flock\"}" > "$FXWT.out"; ps=$(stabilised "$FXWT")
    jq -cn "{type: \"result\", result: \"Fixed E4.\nSTABILISED: zstop | a lock raced | it waits\"}" > "$FXWT.out"; ! rechecked "$FXWT" "$pt" "" "$ps" || exit 7'
  [ "$RC" = 0 ] || fail "a fix that changed only a stabilise card's STABILISED line was not checked again before review, or the check ran when nothing it reads changed: exit $RC, $(cat "$T/$CASE/run.out")"
}

# D3. Bug it catches: a "stabilise" card lands with no account of why its flaky case failed, so nothing shows that the
# change removed the cause. Its reply names none for relstop: it is blocked before the file runs, and the reason says so.
t_optnocause() {
  ovrun stabilise 'echo steady > f.test.sh' 10 'Done: made it steadier.'
  [ "$RC" != 0 ] && [[ $WHY == "the verdict is stabilise, and the build's reply names no cause for the flaky case relstop: it ends with a line "*'`STABILISED: <case> | '* ]] \
    || fail "a stabilise card with no cause named was not blocked with that reason: exit $RC, $WHY"
  [ ! -e "$STUB/mainran" ] || fail "the file ran though the check already failed: $(cat "$STUB/mainran")"
}

# D4. Bug it catches: a "stabilise" card is not held to the cost of its recent runs, so one dearer than them lands, or
# is blocked only as not faster than its old median (4), as the old check held every card that kept its file and added
# no test file. At 23 CPU s against a median of 22 it is blocked, and the reason names the verdict and that figure.
t_optdearer() {
  ovrun stabilise 'echo steady > f.test.sh' 23 "$FIXED"
  [ "$RC" != 0 ] && [ "$WHY" = 'the file is dearer than the median of its recent runs (22 CPU s), which the verdict stabilise does not allow: 23 CPU s now (its run on main'"'"'s code in the same step gave no CPU seconds)' ] \
    || fail "a stabilise card dearer than its recent runs was not blocked naming the verdict and the figure: exit $RC, $WHY"
}

# Recent runs whose median (32 CPU s) and slowest run (36) are whole-suite figures, far below a run of the file alone.
SUITERUNS32='32.0 CPU s (whole suite, passed), 28.0 CPU s (whole suite, passed), 36.0 CPU s (whole suite, passed)'
# #1864 Bug it catches: a stabilise card that made its file cheaper than main (60 CPU s against main's 70, both run
# alone in the same step) was blocked against the 32 CPU s median of whole-suite runs, which main itself does not meet.
t_optmainstable() {
  OVRUNS=$SUITERUNS32 ovrun stabilise 'printf "%s\n" steady "# cpu 60" > f.test.sh' 1 "$FIXED" f.test.sh '# cpu 70'
  [ "$RC" = 0 ] || fail "a stabilise card cheaper than main in the same step was blocked: $WHY"
  [ "$(st 'select(.step == "bugproof") | "\(.result) \(.speed.before) \(.speed.after)"')" = 'ok 70 60' ] || fail "the bugproof line does not hold main's cost: $(st 'select(.step == "bugproof")')"
  [ "$(grep -c '^f.test.sh$' "$STUB/mainran")" = 2 ] || fail "the file did not run once on main and once with the change: $(cat "$STUB/mainran")"
}

# #1864 Bug it catches: as t_optmainstable, for a keep card, whose rule is stricter (less than its figure): 60 CPU s
# against main's 70 in the same step passes, though it is over every recent run.
t_optmainkeep() {
  OVRUNS=$SUITERUNS32 ovrun keep 'printf "%s\n" lean "# cpu 60" > f.test.sh' 1 'Done.' f.test.sh '# cpu 70'
  [ "$RC" = 0 ] || fail "a keep card cheaper than main in the same step was blocked: $WHY"
  grep -qF "it passed in 60 CPU s, lower than its cost on main's code in the same step, 70 CPU s." "$FXWT.unfixed" || fail "the review is not shown main's cost: $(cat "$FXWT.unfixed")"
}

# #1864 Bug it catches: the run on main lets a keep card through that is dearer than main (55 CPU s against 50), or
# blocks it with a reason that does not name both numbers.
t_optmaindearer() {
  ovrun keep 'printf "%s\n" lean "# cpu 55" > f.test.sh' 1 'Done.' f.test.sh '# cpu 50'
  [ "$RC" != 0 ] && [ "$WHY" = 'the file costs 55 CPU s with the change against 50 CPU s on main in the same step, and the verdict keep asks for less' ] \
    || fail "a keep card dearer than main in the same step was not blocked naming both numbers: exit $RC, $WHY"
}

# #1864 Bug it catches: a stabilise card held to main's run with no room for the spread of two runs: 54 CPU s against
# main's 50 is within MAINSLACK (1.10) times it and passes; 56 would not.
t_optmainslack() {
  ovrun stabilise 'printf "%s\n" steady "# cpu 54" > f.test.sh' 1 "$FIXED" f.test.sh '# cpu 50'
  [ "$RC" = 0 ] || fail "a stabilise card within 1.10 times main's cost was blocked: $WHY"
  grep -qF "it passed in 54 CPU s, at most 1.10 times its cost on main's code in the same step, 50 CPU s." "$FXWT.unfixed" || fail "the review is not shown the limit: $(cat "$FXWT.unfixed")"
}

# #1864 Bug it catches: the room of t_optmainslack has no end: a stabilise card at 56 CPU s against main's 50, over
# 1.10 times it, is blocked, and the reason names both numbers and the limit.
t_optmainslackover() {
  ovrun stabilise 'printf "%s\n" steady "# cpu 56" > f.test.sh' 1 "$FIXED" f.test.sh '# cpu 50'
  [ "$RC" != 0 ] && [ "$WHY" = "the file costs 56 CPU s with the change against 50 CPU s on main in the same step, over the 1.10 times main's cost that the verdict stabilise allows" ] \
    || fail "a stabilise card over 1.10 times main's cost was not blocked naming both numbers: exit $RC, $WHY"
}

# #1864 Bug it catches: a run on main that fails gives a figure the card is held to, or blocks the card. The check
# falls back to the recent runs (median 22, slowest 24): 25 CPU s is over both, and the reason says main's run failed.
t_optmainfail() {
  ovrun keep 'printf "%s\n" lean "# cpu 25" > f.test.sh' 1 'Done.' f.test.sh "$(printf '%s\n' '# cpu 30' '# fail')"
  [ "$RC" != 0 ] && [ "$WHY" = "the file is not faster than the median of its recent runs (22 CPU s), as the verdict keep asks: 25 CPU s now (its run on main's code in the same step failed)" ] \
    || fail "a keep card whose run on main failed was not held to its recent runs, naming that failure: exit $RC, $WHY"
}

# Bug it catches (#615): conveyor/README.md says the median on record is used only when the issue has no "Last runs"
# line, but the Board writes "- Last runs, newest first: none" for a file with no runs, and "— CPU s" for each run with
# a clock time only (draftIssue()), and speedproof.sh recentcpu() then uses the median on record (4 here). The guide must name both.
t_optrecentnone() {
  local c
  setup '[]'
  for c in 3 4 5; do
    jq -cn --argjson c "$c" '{time: "2026-11-01T00:00:00Z", how: "full", sha: "abc", files: {"f.test.sh": {result: "ok", sec: $c, cpu: $c}}}' >> "$ST/suiteruns.jsonl"
  done
  # shellcheck disable=SC2034 # read by the commands fx_in runs
  NONE=$(jq -cn '{number: 7, body: "What the Board measured:\n- Last runs, newest first: none"}')
  # shellcheck disable=SC2034 # read by the commands fx_in runs
  CLOCK=$(jq -cn '{number: 7, body: "What the Board measured:\n- Last runs, newest first: — CPU s (a full run), — CPU s (a full run)"}')
  fx_in 'recentcpu "$NONE" f.test.sh; recentcpu "$CLOCK" f.test.sh'
  [ "$(cat "$T/$CASE/run.out")" = $'4\tits median on record\n4\tits median on record' ] \
    || fail "an issue whose Last runs line gives no CPU seconds did not use the median on record: $(cat "$T/$CASE/run.out")"
  # A text check, as the bug is in the guide's words: it must say a Last runs line with no CPU seconds falls back too.
  tr '\n' ' ' < "$SRC/README.md" | grep -qF 'or the line gives no CPU seconds, the check uses the file'"'"'s median on record.' \
    || fail "conveyor/README.md does not say a Last runs line with no CPU seconds uses the median on record"
}

# D5. Bug it catches: a "keep" card is held to the old median (4) as a speed up was. Cut to 15, below its recent runs
# (22), it passes.
t_optkeepverdict() {
  ovrun keep 'echo lean > f.test.sh' 15 'Done.'
  [ "$RC" = 0 ] || fail "a keep card below its recent runs was blocked: $WHY"
}

# Bug it catches: a card does what its verdict does not ask (the verdict is split; the change only edits the file) and
# is checked as a speed up. It is blocked before the file runs, naming the verdict.
t_optshape() {
  ovrun split 'echo fast > f.test.sh' 15 'Done.'
  [ "$RC" != 0 ] && [ "$WHY" = 'the verdict is split, and the change adds no test file' ] && [ ! -e "$STUB/mainran" ] \
    || fail "a card that does not take the shape its verdict asks was not blocked: exit $RC, $WHY"
  [ "$(st 'select(.step == "bugproof") | .result')" = fail ] || fail "the bugproof line: $(st 'select(.step == "bugproof")')"
}

# ovrun() of the change <change> under <verdict>, with g.test.sh on main: it is blocked before the file runs, with the
# reason <reason> and a bugproof line with result fail.
ovshape() { # <verdict> <change> <reason>
  ovrun "$1" "$2" 15 'Done.' g.test.sh 'echo other'
  [ "$RC" != 0 ] && [ "$WHY" = "$3" ] && [ ! -e "$STUB/mainran" ] \
    || fail "a $1 card that does not take the shape its verdict asks was not blocked: exit $RC, $WHY"
  [ "$(st 'select(.step == "bugproof") | .result')" = fail ] || fail "the bugproof line: $(st 'select(.step == "bugproof")')"
}

# Bug it catches: a "merge" card that deletes the file and merges its cases into no other test file passes as a merge
# (its cases are lost).
t_optmergenone() {
  ovshape merge 'rm f.test.sh' 'the verdict is merge, and the change removes the test file f.test.sh without changing another test file'
}

# Bug it catches: a "split" card that adds an unrelated test file and leaves the file as it was passes as a split.
t_optsplitnone() {
  ovshape split 'echo new > h.test.sh' 'the verdict is split, and the change does not change the test file f.test.sh'
}

# Bug it catches: a "speed up" card that deletes the file passes as a delete the judge did not choose.
t_optspeeddelete() {
  ovshape 'speed up' 'rm f.test.sh' 'the verdict is speed up, and the change removes the test file f.test.sh'
}

# Bug it catches: a "keep" card that adds a test file is checked as a split, with its start-up allowance.
t_optkeepsplit() {
  ovshape keep 'echo lean > f.test.sh; echo new > h.test.sh' 'the verdict is keep, and the change adds test files: h.test.sh'
}

# Bug it catches (#613): a "keep" card that merges g.test.sh into the file passes as a keep, held to the file's recent
# runs alone, though that is the merge the judge did not choose. The build's brief of each verdict this check holds
# tells the build so, or a build follows the brief and is blocked (the stabilise brief is checked in t_optstable).
t_optkeepmerge() {
  local v n
  ovshape keep 'echo merged > f.test.sh; rm g.test.sh' 'the verdict is keep, and the change removes test files, as a merge does: g.test.sh'
  for v in 'speed up' keep; do
    ISSUE=$(ovissue "$v") fx_in 'speedbrief c7 "$FXWT" f.test.sh "$ISSUE"'
    n=$(grep -cF "The verdict of this issue is $v. The change keeps the file, adds or removes no other test file," "$T/$CASE/run.out")
    [ "$n" = 1 ] || fail "the $v brief does not tell the build to keep the other test files: $(cat "$T/$CASE/run.out")"
    # #1864: the brief compares the file with main's cost in the same step, not with the recent figure.
    grep -qF "and must make it cost less than it costs on main's code, run alone in the same step of the check" "$T/$CASE/run.out" \
      || fail "the $v brief does not compare the file with main's cost in the same step: $(cat "$T/$CASE/run.out")"
  done
}

# Bug it catches: a "delete" card that moves the file's cases into another test file and removes the file passes as a
# delete, though that is the merge the judge did not choose.
t_optdeletemerge() {
  ovshape delete 'rm f.test.sh; echo more >> g.test.sh' 'the verdict is delete, and the change also changes test files, as a merge does: g.test.sh'
}

# Bug it catches: a "merge" card that merges g.test.sh into the file is held to the file's figure alone, as a speed
# up, and blocked though the two files together cost no more than before. f.test.sh (10 CPU s on main) takes in
# g.test.sh, which takes 6 CPU s on main, not its 2 on record (#1573): at 16 CPU s, what the two took apart on main's
# code, it passes; a check that adds g.test.sh's median on record (12 CPU s) blocks it.
t_optmergeinto() {
  ovrun merge 'printf "%s\n" merged "# cpu 16" > f.test.sh; rm g.test.sh' 1 'Done.' f.test.sh '# cpu 10' g.test.sh '# cpu 6'
  [ "$RC" = 0 ] || fail "a merge into the file, as dear as the two files apart, was blocked: $WHY $(cat "$T/$CASE/run.out")"
  grep -qF "it passed in 16 CPU s, not more than what f.test.sh, g.test.sh took run alone on main's code without the change, summed, 16 CPU s." "$FXWT.unfixed" \
    || fail "the review is not shown the summed figure: $(cat "$FXWT.unfixed")"
}

# #1573 Bug it catches: a merge into the file was held to the file's recent runs (median 22 CPU s) plus g.test.sh's
# median on record (2), not to what the two cost on main's code, and f.test.sh was never run without the change. Here
# they take 10 and 2 CPU s on main's code, so a merged f.test.sh at 20 CPU s (under the 24 of the records) is slower.
t_optmergeintostale() {
  ovrun merge 'printf "%s\n" merged "# cpu 20" > f.test.sh; rm g.test.sh' 1 'Done.' f.test.sh '# cpu 10' g.test.sh '# cpu 2'
  [ "$RC" != 0 ] && [ "$WHY" = "the merge costs more than the files apart: f.test.sh take 20 CPU s with the change, over the 12 CPU s that f.test.sh, g.test.sh took without it, run alone on main's code at $(git -C "$R" rev-parse HEAD)" ] \
    || fail "a merge slower than the files apart on main's code passed on the figures on record: exit $RC, $WHY"
  [ "$(st 'select(.step == "bugproof") | "\(.result) \(.speed.before) \(.speed.after)"')" = 'fail 12 20' ] || fail "the bugproof line: $(st 'select(.step == "bugproof")')"
}

# #1573 Bug it catches: a merge into the file that also changes h.test.sh ran only f.test.sh, so h.test.sh could grow
# from 5 to 40 CPU s unchecked. h.test.sh runs with f.test.sh on both sides, and the merge is blocked.
t_optmergeintoother() {
  ovrun merge 'echo merged >> f.test.sh; echo "# cpu 40" >> h.test.sh; rm g.test.sh' 1 'Done.' f.test.sh '# cpu 10' g.test.sh '# cpu 2' h.test.sh '# cpu 5'
  [ "$RC" != 0 ] && [ "$WHY" = "the merge costs more than the files apart: f.test.sh, h.test.sh take 50 CPU s with the change, over the 17 CPU s that f.test.sh, h.test.sh, g.test.sh took without it, run alone on main's code at $(git -C "$R" rev-parse HEAD)" ] \
    || fail "a merge that makes another test file it changes dearer passed: exit $RC, $WHY"
}

# #1573 Bug it catches: the files of a merge into the file fail run alone on main's code, so there is no figure without
# the change; the check must name that failure, not compare the merge with an empty figure. The review is shown the
# output of that failing run (it ran g.test.sh), not of the passing run with the change, which has no g.test.sh.
t_optmergeintomainfail() {
  ovrun merge 'printf "%s\n" merged "# cpu 12" > f.test.sh; rm g.test.sh' 1 'Done.' f.test.sh '# cpu 10' g.test.sh "$(printf '%s\n' '# cpu 2' '# fail')"
  [ "$RC" != 0 ] && [ "$WHY" = "the test files of the merge, f.test.sh, g.test.sh, fail run alone on main's code at $(git -C "$R" rev-parse HEAD) without the change" ] \
    || fail "a merge whose files fail on main's code was not blocked naming that run: exit $RC, $WHY"
  grep -qx '== g.test.sh' "$FXWT.unfixed" || fail "the block does not show the output of the failing run without the change: $(cat "$FXWT.unfixed")"
}

# Bug it catches (#778): a Rewrite as a direct check card, its issue as the Tests page files it (its title, no verdict
# line, the judge's DIRECT lines), drops the case relpin that a DIRECT line says must keep passing, leaving its name in
# a comment, keeping the longer case relpinclock and the case of one line t_relpinn that calls a helper named relpin,
# and passes as an Optimize card: the rewrite loses that case. It is blocked before the file runs.
t_optdirect() {
  setup '[]'
  fx_wt "printf '%s\n' 't_relstop() { :; }' '# relpin was here' 't_relpinclock() { :; }' 't_relpinn() { relpin narrow; }' > f.test.sh" f.test.sh "$(printf '%s\n' 't_relstop() { :; }' 't_relpin() { :; }' 't_relpinclock() { :; }' 't_relpinn() { relpin narrow; }')"
  # shellcheck disable=SC2034 # read by the commands fx_in runs
  ISSUE=$(jq -cn '{number: 7, title: "Rewrite the test file f.test.sh as direct checks", body: ([
    "This test file checks what it protects through a proxy.", "", "Its proxy parts (what it protects | the direct check | the cases that must keep passing):",
    "- DIRECT: the install holds the right files | compare the installed list with the manifest | `relstop`, relpin"] | join("\n"))}')
  fx_in 'optproof c7 "$FXWT" "$ISSUE" f.test.sh'
  [ "$RC" != 0 ] && [ "$WHY" = "the verdict is indirect, and the change drops cases of f.test.sh that the issue's DIRECT lines say must keep passing: relpin" ] && [ ! -e "$STUB/mainran" ] \
    || fail "a rewrite that drops a case its DIRECT lines name was not blocked: exit $RC, $WHY"
  [ "$(st 'select(.step == "bugproof") | .result')" = fail ] || fail "the bugproof line: $(st 'select(.step == "bugproof")')"
}

# Bug it catches (#827): a DIRECT line with a | in its check text ("P3=off | on, which ...") made the words after it
# the case list, and a judge named a case another file defines (snapfixlive), so a rewrite that keeps every case of
# its file was blocked for dropping cases the file never had. The check reads only the case names the file defines on
# the card's base commit (relstop) and passes; a DIRECT line that names no case of the file, or no case at all, is
# passed over, as the log says.
t_optdirectbar() {
  OVLINES=$(printf '%s\n' '- DIRECT: the stop is clean | control rules P3=off | on, which t_relstop already asserts | relstop, snapfixlive' \
    '- DIRECT: the loop lands | run the loop | no case named here' 'DIRECT: the slot is freed | no cases named |')
  ovrun indirect "printf '%s\n' 't_relstop() { :; }' 't_direct() { :; }' > f.test.sh" 15 'Done.' f.test.sh 't_relstop() { :; }'
  [ "$RC" = 0 ] || fail "a rewrite that keeps every case its DIRECT lines name was blocked: $WHY $(cat "$T/$CASE/run.out")"
  grep -qF 'conveyor: card c7: a DIRECT line of its issue (the loop lands) names no case f.test.sh defines, so no case of it is checked' "$T/$CASE/run.out" \
    || fail "the log does not say a DIRECT line names no case of the file: $(cat "$T/$CASE/run.out")"
  grep -qF 'conveyor: card c7: 1 DIRECT line(s) of its issue name no case, so no case of them is checked' "$T/$CASE/run.out" \
    || fail "the log does not say a DIRECT line with an empty case field was passed over: $(cat "$T/$CASE/run.out")"
}

# Bugs it catches (#827): speedproof.sh directcases() kept only case names of one word, so a JavaScript case whose name has spaces
# was never checked and a rewrite could drop it; and it copied the base file to a path built from the issue's file
# name, so a name with ../ in it wrote outside the copy's directory. The case with spaces is kept, and a file beside
# the worktree that the ../ name points to is left as it was.
t_directcases() {
  setup '[]'
  local w=$T/$CASE/wt
  mkdir -p "$w" && git -C "$w" init -q && printf '%s\n' "test('under reduced motion nothing animates', () => {});" > "$w/f.test.mjs" \
    && git -C "$w" add f.test.mjs && git -C "$w" -c user.name=t -c user.email=t@example.com commit -qm base || fail "the base commit"
  echo kept > "$T/$CASE/out.test.mjs"
  # shellcheck disable=SC2034 # read by the commands fx_in runs
  ISSUE=$(jq -cn '{body: "DIRECT: motion | run it | under reduced motion nothing animates, snapproof"}')
  mkdir -p "$T/$CASE/tmp"
  # The copy's directory is made under $T/$CASE/tmp, so ../../out.test.mjs from it is the file above.
  FXWT=$w TMPDIR=$T/$CASE/tmp fx_in 'directcases c7 "$FXWT" "$ISSUE" f.test.mjs; directcases c7 "$FXWT" "$ISSUE" ../../out.test.mjs'
  [ "$(head -n 1 "$T/$CASE/run.out")" = 'under reduced motion nothing animates' ] || fail "a case name with spaces was not checked: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/out.test.mjs")" = kept ] || fail "a ../ file name in the issue wrote outside the copy's directory"
}

# Bug it catches (#798): speedproof.sh casesgone() read a JavaScript case's name from its unescaped start line, so an escaped quote
# in it (test('... project\'s', ...)) ended the name early and a case the file still holds was read as gone, which
# blocked speedproof.sh optproof() and hollowproof(). Only the case the file does not hold is gone.
t_optdirectescape() {
  setup '[]'
  mkdir -p "$T/$CASE/wt"
  printf '%s\n' "test('the switch changes the rows to that project\\'s', () => {" '  x();' '});' 'it("a \"quoted\" name", () => {});' \
    'test(`a tick \` name`, () => {});' > "$T/$CASE/wt/f.test.mjs"
  fx_in "casesgone \"\$T/\$CASE/wt\" f.test.mjs \"\$(printf '%s\n' \"the switch changes the rows to that project's\" 'a \"quoted\" name' 'a tick \` name' 'gone one')\""
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'gone one' ] || fail "cases with escaped quotes in their names were read as gone: exit $RC, $(cat "$T/$CASE/run.out")"
}

# Bug it catches: speedproof.sh casestarts() read a case start in the text of a heredoc or a quoted string of a shell
# test file (t_three() in the file a case writes), or in a triple-quoted string of a Python one, as a case of the file,
# so casesgone() held a case the file does not run, and the debugger's check (tadebug()) took it as a case.
t_casesfixture() {
  setup '[]'
  mkdir -p "$T/$CASE/wt"
  printf '%s\n' 't_one() {' "  cat > a.sh <<'EOF'" 't_three() { :; }' 'EOF' "  echo '" 't_four() { :; }' "' > b.sh" '}' > "$T/$CASE/wt/f.test.sh" \
    && printf '%s\n' 'X = """' 'def test_doc():' '"""' 'def test_real():' '    pass' > "$T/$CASE/wt/test_f.py" || fail "the test files"
  fx_in "casesgone \"\$T/\$CASE/wt\" f.test.sh \"\$(printf '%s\n' one three four)\"; casesgone \"\$T/\$CASE/wt\" test_f.py \"\$(printf '%s\n' test_doc test_real)\""
  [ "$RC" = 0 ] && [ "$(paste -sd ' ' "$T/$CASE/run.out")" = 'three four test_doc' ] \
    || fail "casesgone of one, three, four in f.test.sh and of test_doc, test_real in test_f.py did not read the cases in fixture text as gone: exit $RC, $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#799): card() sends a Rewrite as a direct check card (REWRITE) to speedproof.sh optproof(); without that route it
# goes to the bug-card check, which never reads its DIRECT lines, so a build that drops the case relpin they name is
# not blocked for it. A whole card run, as only it shows which check card() picks for the issue's title.
t_optdirectcard() {
  setup "[$(issue 7 2026-01-01 bug | jq -c '.title = "Rewrite the test file f.test.sh as direct checks"
    | .body = "- DIRECT: the install holds the right files | compare the installed list with the manifest | relpin"')]"; nopush
  printf '%s\n' 't_relstop() { :; }' 't_relpin() { :; }' > "$R/f.test.sh"
  git -C "$R" add f.test.sh && git -C "$R" commit -qm 'a test' && git -C "$R" push -q origin main || fail "main's files"
  echo "printf '%s\n' 't_relstop() { :; }' > f.test.sh" > "$STUB/build"
  # The session names its id, so a resume of a proof-check block (issue 1309: only a failed session is resumed) would be seen.
  printf '%s\n' '{"type":"system","session_id":"0aa1-b2"}' '{"type":"result","is_error":false,"usage":{"input_tokens":10,"output_tokens":5}}' > "$STUB/claude-usage"
  loop run >/dev/null || fail "run exited non-zero"
  [ "$(st 'select(.step == "blocked") | .reason')" = "build: the verdict is indirect, and the change drops cases of f.test.sh that the issue's DIRECT lines say must keep passing: relpin" ] \
    || fail "card() did not send a Rewrite card to the Optimize check: $(st 'select(.step | IN("review", "blocked", "landed"))')"
  # Issue 1303. Bug it catches: a proof-check block's reason starts "build: " as a failed session's does, and the
  # metrics counted it as "session failed". Its blocked line names its class, and the snapshot's metrics give it.
  [ "$(st 'select(.step == "blocked") | .class')" = "proof check" ] \
    && [ "$(loop snapshot --fresh 2>/dev/null | jq -r '.metrics.cards[] | select(.issue == 7) | .metrics.blockClass')" = "proof check" ] \
    || fail "the Optimize check's block of #7 is not in the class proof check: $(st 'select(.step == "blocked")'): $(loop snapshot --fresh 2>/dev/null | jq -c '.metrics.cards')"
  [ "$(wc -l < "$STUB/sessions")" = 1 ] && ! grep -q -- --resume "$STUB/sessions" && [ "$(st 'select(.step == "blocked") | .resumed')" = null ] \
    || fail "the proof-check block of #7 resumed its build session: $(cat "$STUB/sessions"): $(st 'select(.step == "blocked")')"
}
