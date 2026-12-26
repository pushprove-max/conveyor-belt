# SPDX-License-Identifier: Apache-2.0
# What test.cardSpine (docs/configuration.md, The Card Spine) changes in the tests a card owes (#2998); lib/prompts.sh
# sources this file. One text says it, so the builder and the reviewer read the same rule: cardrules() adds it after the
# card rules, and names() puts it (SPINE) at the end of the review prompt's tests-and-words bullet. The build brief's
# `# What the review will check` copies that bullet (reviewrule(), lib/willcheck.sh) with SPINEBRIEF in its place: the
# whole text there would take the room of the review's findings (WILLCHECK_MAX), and the brief's card rules hold it.
# With no Spine, none of them changes; nor while the rule Skip the Test step is on (no card runs the Spine) or
# pipelineFiles is empty (the Spine guards no core path): the text is then empty, as with no Spine.
# A core path is given by the pack file the session can read whole, never only by the area rules the prompt holds
# (cardrules() gives only those of the paths the issue names), and an area is core only when one of the first 10
# lines of its rule file is exactly `Core: yes` (spinecore()): an area rule can be test hygiene alone. The engine reads
# the mark and the text lists the marked globs, so neither the session nor the review judges a rule file's words.

# The text spinetext() gave names() for the pack it last read: empty with no Spine, or before names() runs.
# shellcheck disable=SC2034 # set in lib/prompts.sh, read there and in lib/willcheck.sh
SPINE=''
# True when the rule Skip the Test step is on in the record the card started on (CARDCTL, which its sessions read), else
# in the live one; a record that cannot be read is off. testskip() (lib/testrun.sh) reads the rule through it.
testskipon() { [ "$(jq -r '.rules.testskip' <<<"${CARDCTL:-$(ctl 2>/dev/null)}" 2>/dev/null)" = true ]; }
# What the build brief's copy of the review's tests-and-words bullet says in place of SPINE (reviewrule()).
# shellcheck disable=SC2034 # read in lib/willcheck.sh
SPINEBRIEF='With `test.cardSpine` set, the Card Spine text at the end of the card rules takes the place of each test rule in this one.'
# The pack's areas as `<glob><tab><rule file>` lines, in the pack's order; nothing with no areas. Fails when the pack
# cannot be read.
spineareas() {
  local a
  packget areas a || return 1
  [ -n "$a" ] && [ "$a" != null ] || return 0
  jq -r 'to_entries[] | "\(.key)\t\(.value)"' <<<"$a"
}
# Of the `<glob><tab><rule file>` lines on stdin (spineareas()), the globs whose rule file, read from main's checkout as
# cardrules() reads it, has a line that is exactly `Core: yes` among its first 10 lines, one a line. A glob whose rule
# file is missing or no plain file is not core. Starts no program, so names() can run it on each wake. With `file`, each
# line is `<glob>  <rule file>`, as `tests spine core` (spinecoreshow()) prints it.
spinemarks() { # [file]
  local g f l ls
  while IFS=$'\t' read -r g f; do
    [ -n "$f" ] && [ -f "$MAIN/$f" ] && mapfile -n 10 -t ls 2>/dev/null < "$MAIN/$f" || continue
    for l in "${ls[@]}"; do
      [ "$l" != 'Core: yes' ] || { if [ "${1:-}" = file ]; then printf '%s  %s\n' "$g" "$f"; else printf '%s\n' "$g"; fi; break; }
    done
  done
  return 0
}
# `conveyor.sh tests spine core` (commands/tests.sh): the core paths, as spinetext() gives them to the cards. Each path
# of pipelineFiles as `<path>  pipelineFiles`, then each glob of areas whose rule file has the mark as
# `<glob>  <rule file>` (spinemarks()), in the pack's order; SPINENOPATH alone when there is none. With or without a
# Spine. Fails when the pack cannot be read or pipelineFiles is not a list of strings.
spinecoreshow() {
  local pf a o
  packget pipelineFiles pf || return 1
  o=$(jq -r 'if . == null then empty elif type == "array" and all(.[]; type == "string") then .[] + "  pipelineFiles"
    else error("pipelineFiles is not a list of paths") end' <<<"${pf:-null}") || return 1
  a=$(spineareas) || return 1
  [ -z "$a" ] || a=$(spinemarks file <<<"$a")
  o=$(printf '%s\n%s' "$o" "$a" | sed '/^$/d')
  printf '%s\n' "${o:-$SPINENOPATH}"
}
# The one line spinecoreshow() prints when no path is core.
SPINENOPATH='No core path: pipelineFiles is empty, and no area rule file has the line Core: yes'
# The core globs of the pack's areas (spinemarks() of spineareas()). Fails when the pack cannot be read.
spinecore() {
  local a
  a=$(spineareas) || return 1
  [ -z "$a" ] || spinemarks <<<"$a"
}
# Prints SPINETEXT with its <core> place filled with the pack's pipelineFiles (", " between) and its <areas> place with
# the marked globs (spinecore(), ", " between; none when there is none) when test.cardSpine lists a file and
# pipelineFiles lists one; nothing when either is unset or [], or when the rule Skip the Test step is on in the record
# the card started on (testskipon()). Fails when the pack cannot be read.
spinetext() {
  local sj pf c g
  packget test.cardSpine sj pipelineFiles pf || return 1
  c=$(jq -nr --argjson s "${sj:-null}" --argjson p "${pf:-null}" \
    'if ($s | type) == "array" and ($s | length) > 0 then ($p // []) | if . == [] then empty else join(", ") end else empty end') || return 1
  [ -n "$c" ] && ! testskipon || return 0
  g=$(spinecore) || return 1
  g=${g//$'\n'/, } c=${SPINETEXT//'<core>'/"$c"}
  printf '%s' "${c//'<areas>'/"${g:-none}"}"
}
# The bug-card check it names is bugproof() (lib/bugproof.sh). The changes with no code a caller can run (test files
# alone, test files and pages that no test reads, comments alone in product files) free a change of both the
# real-caller check and the failing case, as the project's guide says, not only those bugproof() skips: its
# commentsonly() finds JavaScript comments alone, so a shell comment cleanup lost the exception when the text tied it
# to that check.
SPINETEXT='In this project `test.cardSpine` in `.conveyor/project.json` is set: its Card Spine tests guard the core, and these lines take the place of each rule that asks a changed behaviour for a test. A card can change the contents of a file listed in `test.cardSpine` but cannot rename, move or delete it because the Test step reads the list from main. A card that is not a bug and changes no core path needs no new test, and a missing test on it is not a finding. A core path is a file that `pipelineFiles` lists, or a file under one (<core>), or a path that a glob of `areas` in `.conveyor/project.json` maps to an area rule file with a line that is exactly `Core: yes` in its first 10 lines (<areas>), whether or not the issue names the path. A change to a core path needs an executable check that runs the changed code through its real caller, and one with none is a finding. A bug card needs one focused regression case, new or existing, in the file that owns the behaviour, that fails on main'"'"'s code for the reason the issue names and passes with the fix; a bug card with none is a finding, a heals batch card too. A change with no code a caller can run (a change to test files alone, to test files and pages that no test reads, or to comments alone in product files), needs neither an executable check nor a failing case. Only the follow-up of a finding marked `[cleanup]` needs no test that must fail.'

# The state line of a Spine that no card runs, the line of a Spine with an empty pipelineFiles (spinetext() gives no
# Spine text in either state), and the advice for a slow Spine (<n>: its total in seconds), as
# `conveyor.sh tests spine` (spineshow()) and doctor (spinedoctor()) print them.
SPINESKIPPED='The Spine is set, but the rule Skip the Test step is on: cards do not run it, and the rules for fewer tests are off'
SPINENOCORE='The Spine is set, but pipelineFiles names no core path: the rules for fewer tests are off'
SPINESLOW="The Spine takes <n> s: each card's Test step runs it"
# `conveyor.sh tests spine` (commands/tests.sh): each file of <spine json> (test.cardSpine, empty or null for none)
# with its median run time in the record of suite runs ($SUITERUNS, lib/suiterecord.sh), the total, the state line
# for <testskip> (the control record's rules.testskip), SPINENOCORE when <pipelineFiles json> (the pack's, empty or
# null for none) is unset or [], and SPINESLOW when the total is over 120 s and <testskip> is not true (with the rule
# on, no card runs the Spine, so SPINESLOW's "each card's Test step runs it" is not so). A file's time is the
# median of its `sec` in the record's lines that give one (a line that is no JSON is skipped); the total sums the files
# with a time, a file the list names twice once. An empty list or no key is no Spine, as listcmd() (lib/cardlist.sh)
# reads it.
spineshow() { # <spine json> <testskip> <pipelineFiles json>
  local d
  d=$(spinerunsjq) || return 1
  { cat "$SUITERUNS" 2>/dev/null || :; } | jq -rRn --argjson s "${1:-null}" --arg skip "$2" --argjson p "${3:-null}" \
    --arg off "$SPINESKIPPED" --arg nocore "$SPINENOCORE" --arg slow "$SPINESLOW" "$d"'
    def r: . * 10 | round / 10;
    spineruns as $runs
    | (if ($s | type) == "array" then reduce $s[] as $f ([]; if any(.[]; . == $f) then . else . + [$f] end) else [] end) as $l
    | [$l[] as $f | {f: $f, m: filemed($runs; $f)}] as $rows
    | ([$rows[].m | numbers] | add // 0) as $t
    | ($rows[] | "\(.f)  " + (if .m == null then "no run on record" else "\(.m | r) s" end)),
      (if ($l | length) > 0 then "Total: \($t | r) s" else empty end),
      (if ($l | length) == 0 then "No Spine is set: a card chooses its test files"
       elif $skip == "true" then $off
       else "Cards run the Spine" end),
      (if ($l | length) > 0 and ($p // []) == [] then $nocore else empty end),
      (if $t > 120 and $skip != "true" then $slow | sub("<n>"; "\($t | r)") else empty end)'
}
# The jq definitions spineshow() and spinepropose() read the record of suite runs with: med() of jq/metrics.jq (the
# median, null for no time), spineruns (the `files` object of each line that is JSON, in order) and filemed($runs; $f)
# (the median of $f's numeric `sec` in those runs). Fails, saying so, when metrics.jq cannot be read.
spinerunsjq() {
  local d
  d=$(<"$HERE/jq/metrics.jq") || { echo "conveyor: $HERE/jq/metrics.jq could not be read" >&2; return 1; }
  printf '%s\n%s' "$d" 'def spineruns: [inputs | fromjson? | objects | .files | objects];
    def filemed($runs; $f): [$runs[] | .[$f] | objects | .sec | numbers] | med;'
}
# doctor's lines for a project with a Spine (test.cardSpine not unset or []), none for one with none: a `missing:` line
# for each file of the list that git does not track in main's checkout, as a card's Test step stops at it when the step
# runs (spinelist(), lib/cardlist.sh; with the rule on, or teststep solo alone, cardtest() runs no Spine); a `warning:` line when the rule Skip the Test step is on, as no card runs the Spine
# then; a `warning:` line when pipelineFiles is unset or [], as the rules for fewer tests are then off (spinetext());
# a `note:` line of SPINESLOW when its total is over 120 s and the rule is off; one `note:` line when the pack's
# areas map a glob and no area rule file is marked core (spinemarks()); and the Release-Tier line when the last whole-suite run is old or
# missing (releasedoctor()). Fails when it prints a `missing:` line.
# With no Spine, after setup's answer later (the file SPINELATER of the state folder), one `note:` line that points
# to `tests spine`, and the file goes, so the next doctor run says it no more.
spinedoctor() {
  local sj pf f s o a rc=0
  packget test.cardSpine sj pipelineFiles pf || return 1
  if ! jq -e 'arrays | length > 0' <<<"${sj:-null}" >/dev/null 2>&1; then
    [ ! -e "${STATE%/*}/$SPINELATER" ] || { echo "note: No Card Spine is set: see tests spine"; rm -f "${STATE%/*}/$SPINELATER"; }
    return 0
  fi
  while IFS= read -r f; do
    [ "$(git -C "$MAIN" -c core.quotePath=false ls-files -- ":(literal)$f" 2>/dev/null)" != "$f" ] || continue
    echo "missing: $f in git, which test.cardSpine in .conveyor/project.json names (each card whose Test step runs stops at a Spine file git does not track); fix: commit $f, or take it out of test.cardSpine"
    rc=1
  done < <(jq -r '.[]' <<<"$sj" | awk '!s[$0]++')
  s=$(ctl 2>/dev/null | jq -r '.rules.testskip' 2>/dev/null) || s=''
  o=$(spineshow "$sj" "$s" "$pf") || return 1
  ! grep -qxF "$SPINESKIPPED" <<<"$o" \
    || echo "warning: $SPINESKIPPED; fix: turn the rule Skip the Test step off (conveyor.sh control rules testskip=off, or Rules on the Board), or empty test.cardSpine"
  ! grep -qxF "$SPINENOCORE" <<<"$o" \
    || echo "warning: $SPINENOCORE; fix: name your core paths in pipelineFiles in .conveyor/project.json, or empty test.cardSpine"
  grep -F "${SPINESLOW%%<n>*}" <<<"$o" | sed 's/^/note: /'
  a=$(spineareas) || return 1
  [ -z "$a" ] || [ -n "$(spinemarks <<<"$a")" ] \
    || echo "note: No area rule file is marked core (Core: yes): only pipelineFiles are core paths"
  releasedoctor "$sj"
  return $rc
}
# The days after which the last whole-suite run is old: doctor's Release-Tier line (releasedoctor()) and the Tests
# page's (the snapshot's tests.releaseTier.staleDays, releasetier() in pylib/snapshot/tests.py) read this one number.
RELEASESTALE=14
# doctor's Release-Tier line, for a project with a Spine (<spine json>, from spinedoctor()): the count of main's test
# files (testtracked(), lib/issues.sh, as the snapshot's tests.releaseTier counts them) that the Spine does not name,
# and the date of the last whole-suite run (SPTIMED's suitetimed, lib/testfiles.sh: the newest line of $SUITERUNS with
# a number in wall; a run by hand, a stopped run or one that reused cached passes has none), when that run is over
# RELEASESTALE days old or there is none; else nothing. The date says when every file last ran together, not when
# each file last ran: a card that changes a file, Push landed with its check, a run of chosen files by hand or a
# cached run can run some of them since. Its fix is a step that makes a whole run: full-test --no-cache, after setting
# test.full when the pack names none (fulltest(), lib/fulltest.sh, runs nothing then). Starts no run.
releasedoctor() { # <spine json>
  local n w f fix='run every file of the suite (conveyor.sh full-test --no-cache: with test.cache set, a run that reuses cached passes is not a whole run)'
  n=$(testtracked 2>/dev/null | grep -cvxF -f <(jq -r '.[]' <<<"$1")) || n=0
  packget test.full f 2>/dev/null || f=''
  [ -n "$f" ] || fix="set test.full in .conveyor/project.json to the command that runs every test file, then $fix"
  w=$({ cat "$SUITERUNS" 2>/dev/null || :; } | jq -rRn --argjson d "$RELEASESTALE" --arg now "$(clock)" "$SPTIMED"'
    [inputs | fromjson? | objects] | suitetimed | .time | strings // ""
    | if . != "" and ($now | fromdate) - (fromdate? // 0) <= $d * 86400 then empty
      elif . == "" then "no whole run on record" else "last whole run \(.[0:10])" end') || w=''
  [ -z "$w" ] || echo "warning: Release Tier: $n file$([ "$n" = 1 ] || echo s), $w; fix: $fix"
}
# The file of the state folder that setup's answer later to its Spine question writes, and that spinedoctor() reads
# and takes away.
SPINELATER=spine-later
# The most files setup's first Spine (spinepropose()) names.
SPINEPROPOSE=8
# Setup's first Card Spine (setup(), lib/setup.sh), from the tracked test files of main's checkout by <patterns> (a
# JSON list of globs, as tests.patterns; testonly(), lib/cardlist.sh, with the TESTRX names() makes of them, and with
# no runner of the pack's test commands (TESTRUNNERS, as names() makes it: `tests spine add` refuses one): of those
# with a failure in the record of suite runs ($SUITERUNS), the SPINEPROPOSE fastest by their median `sec` (as
# spineshow() reads it; a file with no time after those with one); with none, the SPINEPROPOSE that the most commits
# of the last 90 days on HEAD change. Prints `runs` or `git` on its first line, then the files, one a line; `none`
# alone when neither gives a file; nothing when no tracked file is a test file. Fails when a read fails. With <test
# command> (setup's --test while there is no pack), the runners are those of that command, not the pack's.
spinepropose() { # <patterns> [<test command>]
  # The file list goes to jq as a file: as an argument, a large tree passes Linux's 128 KiB limit of one.
  local TESTRX TESTRUNNERS='' RUNNERTEST=${2:-} fs d p
  TESTRX=$(jq -r "$GLOBRX"'globsrx' <<<"$1") && [ -n "$TESTRX" ] || return 1
  TESTRUNNERS=$(runnerfiles | testpaths) || return 1
  fs=$(git -C "$MAIN" -c core.quotePath=false ls-files | testonly) || return 1
  [ -n "$fs" ] || return 0
  d=$(spinerunsjq) || return 1
  p=$({ cat "$SUITERUNS" 2>/dev/null || :; } | jq -rRn --rawfile f <(printf '%s\n' "$fs") --argjson n "$SPINEPROPOSE" "$d"'
    spineruns as $runs
    | [$f | split("\n")[] | select(. != "") as $x | select(any($runs[]; .[$x] | objects | .result == "fail"))
        | {f: $x, m: filemed($runs; $x)}]
    | sort_by(.m == null, .m, .f) | .[:$n][].f') || return 1
  [ -z "$p" ] || { printf 'runs\n%s\n' "$p"; return 0; }
  p=$(git -C "$MAIN" -c core.quotePath=false log --since=90.days.ago --format= --name-only HEAD 2>/dev/null \
    | jq -rRn --rawfile f <(printf '%s\n' "$fs") --argjson n "$SPINEPROPOSE" '
      reduce (inputs | select(. != "")) as $x ($f | split("\n") | map(select(. != "") | {key: ., value: 0}) | from_entries;
        if has($x) then .[$x] += 1 else . end)
      | to_entries | map(select(.value > 0)) | sort_by(-.value, .key) | .[:$n][].key') || return 1
  if [ -n "$p" ]; then printf 'git\n%s\n' "$p"; else echo none; fi
}
