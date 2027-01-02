# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# The full test suite (README.md, The full test suite): the pack's test.full, run on main when the Board asks, never by
# the loop or a card. `conveyor.sh full-test` (the Board's "Run full test suite") runs it and pushes nothing;
# `full-test push` ("Push landed") runs it and, green, pushes the commit it tested. A push over a red run is Push anyway
# (pushanyway(), lib/pushanyway.sh). A pack with no test.full has neither (exit 2).
# One at a time per project: $FULLTEST.lock is held from the ask to the end of the run and its push; an ask while it is held is refused
# (exit 2) and says what runs and since when. The ask returns once the run has started: the run goes on in the background (its output
# in $FULLTEST.log), so the Board is not kept waiting for a whole suite.
# The run is of main as it is at the ask, in a worktree of that commit alone ($CARDS/fulltest/wt), on one of the
# machine's test slots, as the whole test on main is (tests()). Cards go on landing meanwhile; the push sends the commit
# the run tested, never a later one (push() given that commit: its checks and marks, under the card of the newest
# landing that commit holds and origin lacks). A push with no landed commit to send is refused at the ask.
# The run reuses the whole-suite results of $SUITES (suitereuse(), issue 44) as release-prep does: with a pass of every
# file on the commit itself (a release-prep's, or an earlier run's), no test runs and the run passes; with results on
# an ancestor, only the files that failed there, those the commits since change and those the changed-tests command
# selects for them run (the command is told the list by the file CONVEYOR_SUITE_FILES names), and the other files keep
# that run's ok; else the whole suite runs. Its results go to $SUITES (suitekeep()), for the next run of any of them. As release-prep tells its suite, the command is told the control record's suiteMode as CONVEYOR_SUITE_MODE (serial when it is neither serial nor parallel) and its suiteAtOnce as CONVEYOR_SUITE_AT_ONCE (unset when it is no whole number of 1 or more); a caller's own value of either is kept.
# The files that run go through fullcached() (lib/fullcache.sh): with the pack's test.cache "manifest", a file the test cache keeps as passed is not run, its line `-- ok <file> (cached)`; `full-test --no-cache` (nc) runs each file. Neither reuses an earlier run (suitereuse()): that would skip the manifest checks, the spot check and the files noCache or an impure read keep off.
# A red run pushes nothing, but for Push landed's whose every failed case is judged flaky (below), or is of a file that
# Push anyway skipped (fullheld()): that run, state flaky (failed with one of the second kind), pushes as a green one does. Each case that failed (testfails(): "<file>: <case>", the file alone for a file that failed
# naming no case or ran out of time) runs again alone one time on the same commit, at once (no wait for the machine's
# load, no run of the failed cases together first). The command is told, in its
# CONVEYOR_TEST_RERUN list (README.md, The test step), that every other file of the run passed and, of the case's
# file, to run that case alone. In parallel mode, different cases' reruns go side by side (fullside(), lib/fullside.sh). It is then judged as the nightly whole test judges a case:
# - it passed its one rerun: flaky, an entry of the flaky-test record (flaky()), its source "full test <commit>";
#   in a release, none for a file the run stopped at its time limit, as its hang was the run's load.
# - its rerun timed out, was killed, or failed with words of the machine, the
#   network or a missing program (FULL_OUTSIDE): outside the code, a line of the declined list (declined(), by code)
#   with that reason.
# - its rerun failed without a match for FULL_OUTSIDE: a fix, even when no landed card can be named.
#   With landings origin lacks, fullcause() compares the case at origin to identify a likely landing if it
#   passes there. If that comparison cannot run, the cause is not known and no issue is filed.
#   fullfix() skips cases already covered, then groups the rest by area (areabatch()). An open issue of
#   the area takes new cases as comments. At most five new issues are filed, each for up to AREA_BATCH
#   cases. The remaining cases carry their omitted batch number in leftOutBatch.
# A run that cannot start (its worktree, its test slots) tested nothing: its line says why (state error).
# $FULLTEST (fulltest.jsonl) keeps a line for each run as it ends: time, id (12 hex digits of its own), kind (run; an
# older engine also wrote anyway, for a push over a red run, by who pushed),
# push (asked to push), sha (the commit run or pushed), state (passed, flaky, failed, error with reason, or cut: stopped at its time limit, with reason and notRun, fullcut()), exit, cases (a red
# run's: each {case, file (null: not known; an older engine wrote none), line, runs: its one rerun, passed, failed, timeout or killed, verdict: flaky, fix, declined or
# unconfirmed, why, issue, reused, and a fix case's area}), pushed ({ok, reason}; null:
# nothing was to be pushed), reused (a run's: null for a whole suite, else {sha, time, ran,
# kept, machine}: the run reused, the files rerun, none when nothing ran, the passes kept, and the reused line's
# machine: ssh or devbox when that run ran on a box over ssh or a devbox, or kept passes of one (suitekeep()), else
# local), unconfirmed (a run's: each case neither flaky nor fix, {case, line, why}; none filed an issue), yieldSec (a run's: the seconds its suite gave way to the cards' test runs, fullyield()),
# unrun (a failed run's: the files it did not run, fullunrun(); null when they could not be read) and started (a run's: when its tests started, the started of its line of $WHOLERUNS; null when none ran, as a pass reused whole).
# $FULLTEST.running holds {since, sha, how, id: its line's id in $FULLTEST, pid: the run's process} while the lock is held, once its tests start
# suiteStarted, mode and atOnce (its line of $WHOLERUNS: wholerun(), fullstop()), and, once a red
# run's failed cases are run alone, counts: the whole run's suiteprog(), and unrun as in its line. Each run's files, with their results and
# times, also go to $SUITERUNS (suiterec(), lib/testlist.sh) for the Tests page.
# A run whose process was killed leaves $FULLTEST.running with the lock free (fulldead()): the loop's next check (fullreap()) removes
# the marker and records it as an error line with the reason (as the next ask does), so the end is still on record.
[ -n "${SPLITIDS:-}" ] && [ -n "${PICKEDBYENTRY:-}" ] || . "${BASH_SOURCE[0]%/*}/splithelpers.sh" || return 1 # SPLITIDS (sliceids()); PICKEDBYENTRY (pickedbyentry)
. "${BASH_SOURCE[0]%/*}/gitkeep.sh" && . "${BASH_SOURCE[0]%/*}/fullcache.sh" && . "${BASH_SOURCE[0]%/*}/fullyield.sh" && . "${BASH_SOURCE[0]%/*}/fullstop.sh" && . "${BASH_SOURCE[0]%/*}/fullside.sh" && . "${BASH_SOURCE[0]%/*}/fulllimit.sh" && . "${BASH_SOURCE[0]%/*}/areabatch.sh" && . "${BASH_SOURCE[0]%/*}/fullfix.sh" || return 1 # fullgitkeep(), which fullalone() calls; fullcached(); fullyield(); fullstop(); fulllimit(); fullonce() and fullside(), which fulljudge() calls; fullarea() and areabatch(), which fullfix() calls; fullopen() and fullfix()
declare -F offmain >/dev/null 2>&1 && declare -F branchtip >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/lane.sh" || return 1 # branchtip(), offmain()
declare -F relheldsplits >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/relfix.sh" || return 1 # relheldsplits(), relfixsplit()
declare -F plannewid >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/planrename.sh" || return 1 # plannewid()
# The line $FULLTEST keeps (fullline()) for a run that ended with no result: its $FULLTEST.running is left, and the
# lock is free (a run removes that file before its lock goes, so its process was killed, or the machine stopped). Its
# time is when the run last wrote that file, so the snapshot (suites()), which shows it before the next ask records
# it, and the record name one end. An empty file (or one of white space alone) is a marker too (an ask killed as it
# wrote it, or a full disk), recorded as one that left an empty marker: with the lock free, no run writes it. Fails
# when no such file is there, or when it holds neither a JSON object nor nothing. The caller holds the lock, or found
# it free.
fulldead() {
  local m t
  t=$(p_stat "$FULLTEST.running") && m=$(jq -ce 'objects' "$FULLTEST.running" 2>/dev/null || { [ -z "$(tr -d '[:space:]' < "$FULLTEST.running")" ] && echo '{}'; }) || return 1
  jq -c --argjson t "${t#* }" '{time: ($t | todate), kind: "run", push: (.how == "push"), sha, state: "error",
    reason: "the run ended without a result: its process\(if .pid then " (\(.pid))" else "" end) is gone, and it left \(if .since then "its running marker of \(.since)" else "an empty running marker" end)",
    exit: null, cases: [], pushed: null}' <<<"$m"
}
# fullgone <the line of a run that ended with no end of its own: fulldead()'s, or a stop's>: every place that records
# such a run (fullreap(), fulltest(), fullstop()). Its line of the whole-suite runs first, stopped when its tests had
# started (wholegone()), then its line of $FULLTEST, then its marker removed: a step that fails leaves the marker, and
# the next one records it again (wholerun() adds no line twice). Fails when its line or the marker's removal fails.
# [end]: a run found dead, the time its marker was last written (fulldead()'s); a stop's, none: it ends now.
fullgone() { # <line> [end]
  wholegone "full test" "$(cat "$FULLTEST.running" 2>/dev/null)" "${2:-}" || echo "conveyor: the full test run's line of $WHOLERUNS could not be written" >&2
  FULLRUNID=$(jq -r 'if (.id | type) == "string" then .id else empty end' "$FULLTEST.running" 2>/dev/null) fullline "$1" && rm -f "$FULLTEST.running"
}
# A marker whose run's process is gone, recorded as an error line (as the next ask does, below) and removed, on each maintenance check
# of the loop: with no ask, a marker left by a killed run, or by an engine older than this one, stayed for days and the
# status named that run as the one under way. The line keeps the marker's own time (fulldead()), so the Foreman's wake
# for that end (the snapshot's suites, which keys it by that time) is the same one a poll before the check saw, and a run
# that ended between two polls still wakes it, however old the marker is: a run killed by an outage of days has its end
# seen once, not dropped. A free lock is the proof that no run holds it; the lock is held here, so no run starts
# meanwhile. It is held shared, as the snapshot tries it: a snapshot taken meanwhile finds it free and never shows the
# run as one under way, but as ended (fulldead()) while the marker is there. The line is written before the marker is
# removed: a machine that stops in between leaves the marker, which the loop records again, never a run that is
# recorded nowhere. A line that could not be written leaves the marker.
fullreap() {
  local lk dead
  [ -e "$FULLTEST.running" ] || return 0
  { exec {lk}>>"$FULLTEST.lock"; } 2>/dev/null || return 1
  if flock -n -s "$lk" && dead=$(fulldead 2>/dev/null); then
    if fullgone "$dead" "$(jq -r .time <<<"$dead")"; then echo "conveyor: $(jq -r .reason <<<"$dead"); it is recorded as an error" >&2
    else echo "conveyor: a full test run that ended without a result could not be recorded; its marker is left" >&2; fi
  fi
  exec {lk}>&-; return 0
}
# How far a whole-suite run (this one's, or a release's: commands/release-prep.sh) in <worktree> is, from the cases its
# runner named as ended (cases/ok and cases/failed of its log folder, session.sh testdone()): {done, failed, cases: the
# names of the failed ones, timedout: those of them stopped at their file's `# timeout:` limit (cases/timedout,
# tests/lib.sh run_case), of: the cases it selected, the sum of its `TESTRUN cases=N` lines, null with none; files:
# {done, of, failed}: the files its runner named as ended (`-- ok <file>`, `-- FAIL <file>`), the sum of its
# `TESTRUN files=N` lines (null with none) and the names of those that failed}. The
# lines are read from the logs it wrote (session.sh testlogs()), or from its output when it wrote none, so a runner
# that also prints its log's lines is counted once.
suiteprog() { # <worktree>
  local d=$1.testlog/cases ls logs=()
  mapfile -t logs < <(find "$1.testlog" -maxdepth 1 -type f 2>/dev/null)
  [ ${#logs[@]} -gt 0 ] || logs=("$1.test")
  ls=$(cat "${logs[@]}" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | awk '/^TESTRUN cases=[0-9]+/ { sub(/^TESTRUN cases=/, ""); n += $1; seen = 1 }
    /^TESTRUN files=[0-9]+/ { sub(/^TESTRUN files=/, ""); fn += $1; fseen = 1 }
    /^-- ok / { f = substr($0, 7); sub(/ \(cached\)$/, "", f); print "ok\t" f } /^-- FAIL / { print "failed\t" substr($0, 9) }
    END { print "of\t" (seen ? n + 0 : "null"); print "fof\t" (fseen ? fn + 0 : "null") }')
  { find "$d/ok" -maxdepth 1 -type f 2>/dev/null | sed 's|.*/|ok\t|'; find "$d/failed" -maxdepth 1 -type f 2>/dev/null | sed 's|.*/|failed\t|'
    find "$d/timedout" -maxdepth 1 -type f 2>/dev/null | sed 's|.*/|timedout\t|'; } \
    | jq -Rsc --rawfile ls <(printf '%s' "$ls") '($ls | [split("\n")[] | select(. != "") | split("\t")]) as $l | ($l | map(select(.[0] == "of" or .[0] == "fof") | {(.[0]): (.[1] | fromjson)}) | add) as $n
      | [split("\n")[] | select(. != "") | split("\t")] | [.[] | select(.[0] == "timedout") | .[1]] as $late | map(select(.[0] != "timedout"))
      | {done: length, of: $n.of, failed: map(select(.[0] == "failed")) | length, cases: [.[] | select(.[0] == "failed") | .[1]] | sort,
        timedout: [.[] | select(.[0] == "failed" and IN(.[1]; $late[])) | .[1]] | sort,
        files: ($l | map(select(.[0] == "ok" or .[0] == "failed")) | {done: (map(.[1]) | unique | length), of: $n.fof, failed: [.[] | select(.[0] == "failed") | .[1]] | unique})}'
}
# The whole-suite results of each commit (issues 43 and 44), shared by every whole-suite run: Run full test suite and
# Push landed (fullrun()), release-prep and release (relsuite(), commands/release-prep.sh). One line a commit, the
# newest last: {sha, time, by (the run that made it: full test, push landed, release-prep or release), machine (where
# it ran: local, or ssh or devbox for a release suite on a box over ssh or a devbox, lib/suitehost.sh), files: {<file>: ok or fail}}, each test file of <sha> by its result, as of the run's `-- ok|FAIL <file>` lines; a run that reused one
# has that run's results of the files it did not run; boxed: the files whose result a box gave (suitekeep()). Only a run that named a result for every file it selected (its
# `TESTRUN files=N` lines) is kept. The newest SUITES_KEEP commits are kept.
SUITES=${STATE%/*}/suites.jsonl
SUITES_KEEP=50
# The line of $SUITES on <commit>, else on its nearest ancestor (the fewest commits between), the newest of a tie: a
# later run on an older commit does not hide the result on <commit> or on a nearer one. A run told to run here
# (`release-run ... --machine local`: CONVEYOR_RELEASE_MACHINE) reuses no line of a box over ssh or a devbox. Fails with none.
suitebase() { # <commit>
  local l s d best='' bd=''
  while IFS= read -r l; do
    s=$(jq -r .sha <<<"$l")
    git merge-base --is-ancestor "$s" "$1" 2>/dev/null && d=$(git rev-list --count "$s..$1" 2>/dev/null) || continue
    [ -n "$bd" ] && [ "$d" -ge "$bd" ] || { best=$l; bd=$d; }
  done < <(jq -cR 'fromjson? | objects | select((.sha | type) == "string" and (.files | type) == "object")
    | select(env.CONVEYOR_RELEASE_MACHINE != "local" or (.machine // "local") == "local")' "$SUITES" 2>/dev/null | jq -cs 'reverse[]')
  [ -n "$best" ] && printf '%s\n' "$best"
}
# Whether the suite on <commit> reruns some files only (suitebase()'s line is on an ancestor of <commit>, or on it), and
# the commits since change neither the pack's test settings (test.*) nor a file the pack's suite commands name (a word
# of test.full or test.wholeCommands in the pack: .conveyor/test-full.sh, the engine's runner). A file that only
# test.command or test.changed names (the changed-tests script, which picks files and runs no suite) is not one: its
# change reruns as any changed file does, and the picks are made by that script as it is on <commit>.
# Then <worktree> (a worktree of <commit>) gets <worktree>.files, the files to run: those that did not pass in
# that line, those Push anyway skipped (pushskiplist(), lib/pushanyway.sh), those the commits change or add, and those
# the changed-tests command (test.command, as a card's test step runs it) selects for those changes, which it lists to the file CONVEYOR_TEST_LIST names, in <worktree> with its HEAD
# at the line's commit. Prints the line. 1: the whole suite runs (no line, a test setting or command changed, or the
# command wrote no list); 2: <worktree> could not be put back on <commit>; 3: the line is a pass of every file on
# <commit> itself, and Push anyway skipped none of its files: nothing runs, and the pass counts.
# With release, the files Push anyway skipped are due until a release's own suite passes them (pushskiplist()). Those in
# FULLHELD (fullcached()) are out of the line and of the files to run.
suitereuse() { # <worktree> <commit> [release]
  local wt=$1 sha=$2 l b pk=${PACK#"$MAIN"/} cmd ch=() f w=() skips
  l=$(suitebase "$sha") && l=$(jq -c --arg h "${FULLHELD:-}" '($h | split("\n")) as $h | .files |= with_entries(select(.key | IN($h[]) | not))' <<<"$l") || return 1
  b=$(jq -r .sha <<<"$l")
  skips=$(pushskiplist "$sha" "${3:-}") && { skips=$(grep -vxF -f <(printf '%s\n' "${FULLHELD:-}") <<<"$skips") || [ $? = 1 ]; } || { echo "conveyor: the test files that Push anyway skipped could not be read from $PUSHED.skipped, so the whole suite runs" >&2; return 1; }
  [ "$b" != "$sha" ] || [ -n "$skips" ] || ! jq -e '.files | length > 0 and all(.[]; . == "ok")' <<<"$l" > /dev/null || { printf '%s\n' "$l"; return 3; }
  [ "$(git show "$b:$pk" 2>/dev/null | jq -c .test 2>/dev/null)" = "$(git show "$sha:$pk" 2>/dev/null | jq -c .test 2>/dev/null)" ] || return 1
  mapfile -t ch < <(git diff --name-only --no-renames "$b" "$sha") || return 1
  while read -ra w; do
    for f in "${w[@]}"; do grep -qxF -- "${f#./}" <<<"$(printf '%s\n' "${ch[@]}")" && return 1; done
  done < <(jq -r '.test | [.full, (.wholeCommands // [])[]] | .[] | strings' "$PACK" 2>/dev/null)
  packget test.command cmd && [ -n "$cmd" ] || return 1
  rm -f "$wt.sel"
  git -C "$wt" reset -q "$b" 2>/dev/null && (cd "$wt" && CONVEYOR_TEST_LIST=$wt.sel timeout 300 bash -c "$cmd" > "$wt.sel.out" 2>&1 < /dev/null 8>&-)
  git -C "$wt" reset -q "$sha" 2>/dev/null && [ -z "$(git -C "$wt" status --porcelain --untracked-files=no)" ] || return 2
  [ -f "$wt.sel" ] || return 1
  { jq -r '.files | to_entries[] | select(.value != "ok") | .key' <<<"$l"; printf '%s\n' "${ch[@]}" "$skips"; cat "$wt.sel"; } | grep . | grep -vxF -f <(printf '%s\n' "${FULLHELD:-}") | sort -u > "$wt.files" || return 1
  printf '%s\n' "$l"
}
# Each file that the suite run in <worktree> named as ended so far, by its result: {<file>: ok or fail}.
suiteresults() { # <worktree>
  local logs=()
  mapfile -t logs < <(testlogs "$1")
  cat "${logs[@]}" "$1.test" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | jq -cRn 'reduce (inputs | capture("^-- (?<r>ok|FAIL) (?<f>.+?)(?: \\(cached\\))?$")) as $x ({};
    .[$x.f] |= (if . == "fail" or $x.r == "FAIL" then "fail" else "ok" end))'
}
# The line of the suite run in <worktree> on <commit>, made by <by>, added to $SUITES in place of that commit's line,
# with the files of the line it reused (<reused line>, suitereuse()) that it did not run, and only the files <commit>
# holds; a line that holds a result of a box over ssh or a devbox (its boxed: the files this run ran on a box, and the
# passes it keeps that a box gave, by the reused line's boxed, or all of its files for a box's line with none) is that
# machine's (machine ssh or devbox), as a run told to run here reuses none of it. A run here that ran again every file
# a box gave keeps none of a box's results: its line is local, for such a run to reuse. Prints, for the run's record, null for a whole suite, else {sha, time, ran, kept, machine}: the reused
# line's commit, time and machine, the files rerun and the passes kept. A run that named no result for a file it
# selected, or that failed (<exit> not 0) with no file failed, adds no line and fails.
suitekeep() { # <worktree> <commit> <exit> <by> [reused line]
  local r of f
  r=$(suiteresults "$1") || return 1
  of=$(suiteprog "$1"); of=$(jq -r '.files.of // null' <<<"$of" 2>/dev/null) || return 1
  [ "$of" != null ] && [ "$(jq length <<<"$r")" -ge "$of" ] || return 1
  [ "$3" = 0 ] || jq -e 'any(.[]; . == "fail")' <<<"$r" > /dev/null || return 1
  pushskippass "$2" "$r" "$4" || echo "conveyor: the passes of ${2:0:12} could not be written to $PUSHED.skipped" >&2
  jq -cn --arg s "$2" --arg t "$(clock)" --arg by "$4" --arg m "${SH_KIND:-local}" --slurpfile r <(printf '%s' "$r") --slurpfile o <(printf '%s' "${5:-null}") --rawfile tr <(git ls-tree -r --name-only "$2") '
    $r[0] as $r | $o[0] as $o | ($tr | split("\n") | map({(.): true}) | add) as $has
    | (if $o == null then {} else $o.files | with_entries(select(.value == "ok" and $has[.key] and ($r[.key] | not))) end) as $k
    | (if $o == null then [] else $o.boxed // (if ($o.machine // "local") != "local" then $o.files | keys else [] end) end) as $ob
    | ([($k | keys[] | select(IN($ob[]))), (if $m != "local" then $r | keys[] else empty end)] | map(select($has[.])) | unique) as $bx
    | {sha: $s, time: $t, by: $by, machine: (if $bx == [] then "local" elif $m != "local" then $m else $o.machine end), files: ($k + $r | with_entries(select($has[.key]))), boxed: $bx},
      (if $o == null then null else {sha: $o.sha, time: $o.time, ran: ($r | keys), kept: ($k | length), machine: $o.machine} end)' \
    | { IFS= read -r f && suiteadd "$f" && IFS= read -r f && printf '%s\n' "$f"; }
}
# <line> added to $SUITES in place of its commit's line, under $SUITES.lock: two runs may end at once.
suiteadd() { # <line>
  ( flock 9 && { jq -cR --arg s "$(jq -r .sha <<<"$1")" 'fromjson? | objects | select(.sha != $s)' "$SUITES" 2>/dev/null; printf '%s\n' "$1"; } \
      | tail -n "$SUITES_KEEP" > "$SUITES.new" && mv -f "$SUITES.new" "$SUITES" ) 9>>"$SUITES.lock"
}
# Each whole-suite run that ended, of either starter (#3062), one line a run, the newest last: {time (its end), started,
# kind (release: relsuite(), commands/release-prep.sh; full test: fullrun()), version (a release's, else null), sha,
# state (passed, failed or stopped), done, failed (suiteprog()), flaky (its failed cases judged flaky), red (its failed
# files, flaky-only files removed), redFiltered (true when red excludes flaky-only files), sec, mode (serial or parallel), atOnce,
# machine (local, ssh or devbox)}. Only a run whose tests started writes one (its
# suiteStarted, set as they start: a pass reused whole, suitereuse() 3, runs none and writes none); a run stopped, or
# whose process is gone, gets a stopped one (wholegone()), as does a pass cut at its time limit. A run has one line: a line of its kind, start and commit is not added again,
# so a stop as the run writes its own end adds none. The last WHOLERUNS_KEEP lines are kept; the snapshot's
# fullTest.runs reads them (fulltest(), pylib/snapshot/parts.py). A line that cannot be written fails no run.
WHOLERUNS=$CARDS/suite-runs.jsonl
WHOLERUNS_KEEP=50
# [machine] and [end] default to this process's SH_KIND and now: a run found ended by another process (wholegone()) gives its record's.
wholerun() { # <kind> <version or ""> <commit> <state> <started> <suiteprog() of the run> <its failed cases judged ([{verdict}])> <mode> <atOnce or ""> [machine] [end]
  local l
  l=$(jq -cn --arg t "${11:-$(clock)}" --arg st "$5" --arg k "$1" --arg v "$2" --arg s "$3" --arg r "$4" \
    --slurpfile p <(printf '%s' "$6") --slurpfile j <(printf '%s' "$7") --arg md "$8" --arg at "$9" --arg m "${10:-${SH_KIND:-local}}" \
    '($p[0] // {}) as $p | [($j[0] // [])[]? | objects] as $js
    | [($p.files | objects | .failed)[]? | strings | . as $f
       | ([$js[] | select((.file == $f) or (.case == $f) or ((.case | type) == "string" and (.case | startswith($f + ": "))))]) as $m
       | select($m == [] or any($m[]; .verdict != "flaky"))] as $red
    | {time: $t, started: $st, kind: $k, version: (if $v == "" then null else $v end), sha: $s, state: $r, done: ($p.done // 0),
      failed: ($p.failed // 0), flaky: ([$js[] | select(.verdict == "flaky")] | length), red: $red, redFiltered: true,
      sec:([($t | fromdate) - ($st | fromdate), 0] | max), mode: $md, atOnce: ($at | tonumber? // null), machine: $m}') || return 1
  ( flock 9 && { [ -z "$(jq -cR --arg k "$1" --arg st "$5" --arg s "$3" 'fromjson? | objects | select(.kind == $k and .started == $st and .sha == $s)' "$WHOLERUNS" 2>/dev/null)" ] || exit 0
    { cat "$WHOLERUNS" 2>/dev/null; printf '%s\n' "$l"; } | tail -n "$WHOLERUNS_KEEP" > "$WHOLERUNS.new" && mv -f "$WHOLERUNS.new" "$WHOLERUNS"; } ) 9>>"$WHOLERUNS.lock"
}
# wholegone <kind> <the run's record: $FULLTEST.running, or $RELRUN as it was before its end was written>: the stopped
# line of a run whose tests had started (suiteStarted) and that ended with no end of its own: a stop by the owner or its
# process gone. Every place that writes such an end calls it (fullgone(); releasestop(), relgone(): lib/pick.sh), so no
# run that ran tests is left out. Its counts as the record kept them, else those of its worktree's logs. A record with
# no suiteStarted, whose end is written (ended), or whose suiteResult is passed or failed (an open release keeping a
# finished suite), adds none. Its machine is the record's (a release's machine.kind; a full test runs here), not the
# caller's. [end]: when a run found dead ended (its record's last write: fulldead(), wholefound()), else now, a stop's.
wholegone() { # <kind> <record> [end]
  local r
  r=$(jq -ce 'objects | select((.suiteStarted | type) == "string" and .ended == null and .suiteResult != "passed" and .suiteResult != "failed")' <<<"$2" 2>/dev/null) || return 0
  wholerun "$1" "$(jq -r '.version // ""' <<<"$r")" "$(jq -r .sha <<<"$r")" stopped "$(jq -r .suiteStarted <<<"$r")" \
    "$(jq -ce '.counts | objects' <<<"$r" || suiteprog "$CARDS/$([ "$1" = release ] && echo release || echo fulltest)/wt")" \
    "$(jq -c '.alone // []' <<<"$r")" "$(jq -r '.mode // ""' <<<"$r")" "$(jq -r '.atOnce // ""' <<<"$r")" \
    "$(jq -r '(.machine | objects | .kind) // "local"' <<<"$r")" "${3:-}"
}
# The time <file> was last written: the end of a run whose record it is, found with its process gone (relgone(), relstart()).
wholefound() { local t; t=$(p_stat "$1") && jq -rn --argjson t "${t#* }" '$t | todate'; } # <file>
# The words of the machine, the network or a missing program that put a failure alone outside the code (fulljudge(), through fullonce()).
# "No such file or directory" counts only on the line where a shell or env starts a program: a test that cannot open
# its own file fails in the code.
# shellcheck disable=SC2034 # FULL_OUTSIDE is read by fullonce() in lib/fullside.sh
FULL_OUTSIDE='ECONNREFUSED|ECONNRESET|ETIMEDOUT|ENOTFOUND|EAI_AGAIN|Could not resolve host|Network is unreachable|Temporary failure in name resolution|Connection (refused|reset|timed out)|No space left on device|Disk quota exceeded|Cannot allocate memory|out of memory|command not found|exec: [^ ]+: not found|^([^ ]*/)?(da)?sh: [0-9]+: [^ ]+: not found|is not on PATH|spawn [^ ]+ ENOENT|^([^ ]*/)?(env|(ba|da|z)?sh): (line [0-9]+: )?[^ ]+: No such file or directory'
fulltest() { # [--no-cache] [push]
  local nc=''; [ "${1:-}" != --no-cache ] || { nc=1; shift; }; local how=${1:-run} cmd lk sha o='' dead rid
  case $#:${1:-} in
    0: | 1:push) ;;
    *) echo "usage: conveyor.sh full-test [--no-cache] [push] | stop" >&2; return 2 ;;
  esac
  testconfigured full-test || return $?
  packget test.full cmd || return 1
  [ -n "$cmd" ] || { echo "conveyor: the pack names no full test suite (test.full); nothing run" >&2; return 2; }
  mkdir -p "$CARDS/fulltest" && { exec {lk}>>"$FULLTEST.lock"; } 2>/dev/null || { echo "conveyor: the full test's lock could not be made; nothing run" >&2; return 1; }
  flock -n "$lk" || { echo "conveyor: a full test run is already running$(jq -r '" (\(.how), since \(.since), on \(.sha[0:12]))"' "$FULLTEST.running" 2>/dev/null); this one is not started" >&2; return 2; }
  if dead=$(fulldead); then
    fullgone "$dead" "$(jq -r .time <<<"$dead")" && echo "conveyor: $(jq -r .reason <<<"$dead"); it is recorded as an error" >&2 \
      || { echo "conveyor: a full test run that ended without a result could not be recorded; nothing run" >&2; return 1; }
  fi
  sha=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}") || { echo "conveyor: main could not be read; nothing run" >&2; return 1; }
  [ "$how" = run ] || o=$(fullowed "$sha") || { echo "conveyor: no landed commit of ${sha:0:12} is unpushed; nothing pushed" >&2; return 2; }
  rid=$(plannewid) && [[ $rid =~ ^[0-9a-f]{12}$ ]] || { echo "conveyor: could not make a full test run id; nothing run" >&2; return 1; }
  jq -cn --arg s "$sha" --arg h "$how" --arg t "$(clock)" --arg i "$rid" '{since: $t, sha: $s, how: $h, id: $i}' > "$FULLTEST.running" || return 1; set -m
  # The run holds the lock (lk) to its end. It is given no other descriptor of this process's: the Board's ssh ends with this process, not with the run. It is a process group of its own (set -m, as machineloop() starts a loop), led by the pid its marker keeps: a timeout or the end of the caller's session signals the caller's group, never the run (its test command, under timeout, is a group of its own again). A TERM to the run's process (the marker's pid) stops it: every process under it ends (taend(), lib/testaction.sh), the test command too, which timeout puts in a process group of its own (testonce(), lib/testrun.sh), so a signal to the run's group does not reach it. fullrun() waits on each long step in the background (fullwait(); watch() on the test command), so the trap runs at once, or once a short step under way ends; the stopped run leaves its marker, recorded as a run that ended without a result (fulldead()). The trap writes to the run's log the children it ends ("told to end: ending <pids>", or "no child found") and, once taend() returned, "its children ended": a run whose children outlived it shows if the trap ran. The trap unsets IFS first: it runs with the IFS of the line it cut into, and a TERM in `IFS=$'\t' read` (watch()'s first) left the children's pids one word, so taend() ended none of them and they kept the lock (#3069).
  # shellcheck disable=SC2034 # FULLNOCACHE (full-test --no-cache) is read by fullcached(), lib/fullcache.sh
  ( set +m; trap '' HUP; FULLRUNPID=$BASHPID; trap 'trap "" TERM; unset IFS; FULLKIDS=$(pgrep -P "$FULLRUNPID"); echo "conveyor: full-test: told to end: "${FULLKIDS:+ending }${FULLKIDS:-no child found}; for p in $FULLKIDS; do taend "$p"; done; echo "conveyor: full-test: told to end: its children ended"; exit 143' TERM; exec {LOGFD}>&- && exec {LOGFD}>&2
    jq -c --argjson p "$BASHPID" '. + {pid: $p}' "$FULLTEST.running" > "$FULLTEST.running.new" && mv -f "$FULLTEST.running.new" "$FULLTEST.running"
    FULLNOCACHE=$nc; FULLRUNID=$rid; fullrun "$how" "$sha" "$cmd" "$o"; rm -f "$FULLTEST.running" ) > "$FULLTEST.log" 2>&1 < /dev/null 8>&- &
  set +m; exec {lk}>&-
  case $how in
    run) echo "conveyor: the full test suite is running on ${sha:0:12}; it pushes nothing" ;;
    push) echo "conveyor: the full test suite is running on ${sha:0:12}; green, that commit is pushed" ;;
  esac
}
# `conveyor.sh push-now` (the Board's "Push now"): what landed and is not pushed, pushed as the loop pushes it while the
# rule "Push when a card lands" is on, with no full test run: push() of main through the project's pre-push hook, under
# the card of the newest landing origin lacks, a failure recorded as that card's push line (kind check or transport).
# When main holds no landed commit origin lacks but landed cards on origin's default branch have no pushed line (a push
# that failed after its commit reached the remote: issue 3153), it writes their pushed lines with no push
# (pushfillnow(), lib/push.sh), says how many, and exits 0. Origin's default branch is fetched first (prfetch()), so a
# pull request merged on GitHub counts. When those lines cannot be written as GitHub's merged pull requests cannot be
# read, the refusal says so.
# Refused (exit 2), with the reason and nothing pushed, when main holds no landed commit origin lacks, while a full
# test run holds its lock (Run full test suite or Push landed), or while a release run is under way
# (relshare()); a refusal is written as the last push (nowrefused()), so the Board and Pulse say why rather than
# show the push before it. The ask returns once the push has started:
# it goes on in the background (its output in $PUSHNOW_LOG, the pre-push hook's in the push's own log: push()), so the
# Board is not kept waiting for the pre-push hook.
PUSHNOW_LOG=${STATE%/*}/pushnow.log
pushnow() {
  local lk hk sha o c n rc local_only=''
  [ "${1:-}" != --local ] || { local_only=1; shift; }
  [ $# = 0 ] || { echo "usage: conveyor.sh push-now [--local]" >&2; return 2; }
  mkdir -p "$CARDS/fulltest" && { exec {lk}>>"$FULLTEST.lock"; } 2>/dev/null || { echo "conveyor: the full test's lock could not be made; nothing pushed" >&2; return 1; }
  flock -n "$lk" || { exec {lk}>&-; nowrefused "a full test run is under way$(jq -r '" (\(.how), since \(.since), on \(.sha[0:12]))"' "$FULLTEST.running" 2>/dev/null)"; return 2; }
  exec {lk}>&-
  sha=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}") || { echo "conveyor: main could not be read; nothing pushed" >&2; return 1; }
  prfetch > /dev/null 2>&1 || : # origin's default branch as it is now (a pull request merged on GitHub), else as last fetched
  if ! o=$(fullowed "$sha"); then
    o=$(mktemp) || o=/dev/null
    n=$(pushfillnow 2>"$o"); rc=$?; c=$(cat "$o" 2>/dev/null); [ "$o" = /dev/null ] || rm -f "$o"
    [ $rc = 0 ] && [ "${n:-0}" -gt 0 ] 2>/dev/null \
      && { echo "conveyor: no landed commit of main (${sha:0:12}) is unpushed; wrote $n pushed lines of landed cards whose commits are on $REMOTE/$BRANCH already"; return 0; }
    [ $rc != 2 ] || { nowrefused "no landed commit of main (${sha:0:12}) is unpushed, and the pushed lines of the cards $REMOTE/$BRANCH holds could not be written: ${c:-pushfill failed}"; return 2; }
    nowrefused "no landed commit of main (${sha:0:12}) is unpushed"; return 2
  fi
  read -r c n <<<"$o"
  # The share of the release hold is taken here, before the answer says main is pushed, and the job keeps it to its
  # end (RELKEPT, push()): a release run that begins meanwhile waits for the push rather than refusing it.
  relshare || { rc=$?; [ $rc != 2 ] || nowrefused "$RELNOPUSH" quiet; return $rc; }
  # The push file names this job while it pushes (pushing()), and push() clears it and writes the push's result, by now, at the end (pushlast());
  # $PUSHNOW_LOG gets push()'s line naming the push's own log at once. The job is a process group of its own, as a full test run is (fulltest()).
  set -m; ( set +m; trap '' HUP; exec {LOGFD}>&- && exec {LOGFD}>&2
    # Set, not given on push's line: bash exports those to the test files, whose own pushes then ignored the push rule.
    RELKEPT=$hk; PUSHBY=now; PUSHLOCAL=$local_only; push "$c" "$n" ) > "$PUSHNOW_LOG" 2>&1 < /dev/null 8>&- &
  set +m; exec {hk}>&-
  echo "conveyor: main (${sha:0:12}) is being pushed through the pre-push hook, with no full test run"
}
# A Push now refused for <why> (or a Push anyway, with PUSHBY anyway: pushanyway(), lib/pushanyway.sh): says so (with
# quiet, the caller already did) and writes it as the last push that ended (pushlast(), lib/push.sh: by now, started
# false, why), the result health, the Board and Pulse show.
nowrefused() { # <why> [quiet]
  [ -n "${2:-}" ] || echo "conveyor: $1; nothing pushed" >&2
  local by=now; [ "${PUSHBY:-}" != anyway ] || by=anyway
  pwhy=$1 pcheck='' plog='' PUSHBY=$by pushlast '' ''
}
# The share of the release hold (holdtake(), lib/push.sh) of a push that the caller starts in the background, in the
# caller's hk, for the push to keep (RELKEPT, push()). Refused (exit 2, the reason RELNOPUSH) while a release run is
# under way.
relshare() {
  local rc
  holdtake; rc=$?
  [ $rc != 0 ] || { hk=$RELHOLDFD; return 0; }
  [ $rc = 1 ] || { echo "conveyor: the release hold could not be made; nothing pushed" >&2; return 1; }
  echo "conveyor: $RELNOPUSH" >&2; return 2
}
# "<card> <issue>" of the newest landing in <commit> that origin lacks; fails when there is none.
fullowed() { # <commit>
  local c n s
  ! atorigin "$1" || return 1
  while read -r c n s; do
    git merge-base --is-ancestor "$s" "$1" 2>/dev/null && ! atorigin "$s" && { echo "$c $n"; return 0; }
  done < <(stdb ask lines cards 2>/dev/null | jq -rs 'map(select(.step == "landed")) | reverse[] | "\(.card) \(.issue) \(.sha)"' 2>/dev/null)
  return 1
}
fullline() { local id=${FULLRUNID:-}; [ -n "$id" ] || { id=$(plannewid) && [[ $id =~ ^[0-9a-f]{12}$ ]]; } || return 1; jq -c --arg t "$(clock)" --arg i "$id" '{time: $t, id: $i} + .' <<<"$1" >> "$FULLTEST"; } # <the line, without its time and id>
# The push of <commit> (push()), as {ok, reason}: ok once origin holds it; else, when this push stopped before it
# started (no push line: a release run, the lock, the rules, or pushfirst() when the default branch fetch failed with
# Land as pr or the missing pushed lines could not be written), the why of its last push record ($PUSHFULL, pushlast(),
# lib/push.sh), not an older push line's reason; when a release run refused it (push() exit 3), that reason (RELNOPUSH);
# else the reason of the card's last push line. The push is a process of its own, so push-stop ends it and not this one.
fullpush() { # <commit> <card> <issue>
  local rc t w PUSHBY=full # not on push's line: see push-now
  t=$(date -u +%FT%TZ)
  ( push "$2" "$3" "$1" ) > /dev/null 2>&1; rc=$?; pushshut : # push-stop writes the line of a push it ended
  if atorigin "$1"; then echo '{"ok":true,"reason":null}'
  elif w=$(jq -er --arg c "$2" --arg t "$t" 'select(.by == "full" and .card == $c and .started == false and .time >= $t) | .why // empty' "$PUSHFULL" 2>/dev/null); then
    jq -cn --arg r "$w" '{ok: false, reason: $r}'
  elif [ $rc = 3 ]; then jq -cn --arg r "$RELNOPUSH" '{ok: false, reason: $r}'
  else stdb ask card "$2" | jq -cs --arg c "$2" '{ok: false, reason: (map(select(.step == "push" and .card == $c and (.result | IN("fail", "stopped")))) | last | if .result == "stopped" then "the push was stopped \(.reason)" else .reason // "the push did not reach origin" end)}'; fi
}
fullwait() { local _o=$CARDS/fulltest/step.out _r; mkdir -p "${_o%/*}" || return 1; "${@:2}" > "$_o" & wait $!; _r=$?; printf -v "$1" '%s' "$(<"$_o")"; rm -f "$_o"; return $_r; } # <var> <command> [args]: $(<command>) into <var>, run in the background and waited on, so a stop's TERM trap (fulltest()) runs at once: a trap waits for a foreground child, as $(...) is, to end. It makes its own folder, as fullrun() runs the worktree's setup through it before the worktree add can make the folder
fullrun() { # <run | push> <commit> <command> <"card issue" to push under>
  local how=$1 sha=$2 wt=$CARDS/fulltest/wt rc f out cases='[]' pushed=null state=passed c n l reused=null cm='' t0 wall='' un nu ys sm='' sa='' lim cut=null st0='' ao pg='{}' hs='[]' unrun='[]' FULLHELD=''
  # FULLHELD: the files that Push anyway skipped and no landing changed, which the suite of a push does not run either.
  [ "$how" != push ] || FULLHELD=$(pushskipheld "$sha") || { FULLHELD=''; echo "conveyor: full-test: $PUSHED.skipped could not be read, so the files that Push anyway skipped run too"; }
  [ -z "$FULLHELD" ] || echo "conveyor: full-test: leaves out $(wc -l <<<"$FULLHELD") test file(s): Push anyway skipped them, and no landing changed them since"
  read -r c n <<<"$4"
  export CONVEYOR_SUITE_RECORD=$SUITERUNS
  read -r sm sa < <(ctl 2>/dev/null | jq -r '[(if .suiteMode == "parallel" then "parallel" else "serial" end), (.suiteAtOnce | if type == "number" and . >= 1 and . == floor then floor else "" end)] | join(" ")' 2>/dev/null); export CONVEYOR_SUITE_MODE=${CONVEYOR_SUITE_MODE:-${sm:-serial}}; [ -z "${CONVEYOR_SUITE_AT_ONCE:-$sa}" ] || export CONVEYOR_SUITE_AT_ONCE=${CONVEYOR_SUITE_AT_ONCE:-$sa}; fullwait out eval '{ git worktree remove --force "$wt" 2>/dev/null; rm -rf "$wt" "$wt".*; git worktree prune
    git worktree add -q --detach "$wt" "$sha" && deps "$wt"; } 2>&1 < /dev/null' && { out=$(slot_budget "$(ctl | jq '.suiteAtOnce | numbers | floor' 2>/dev/null)" "fulltest-$REPO") && export CONVEYOR_TEST_BUDGET=$out CONVEYOR_TEST_YIELD=$wt.yield; } && out=$(slot_pool 2>&1) || {
    git worktree remove --force "$wt" 2>/dev/null
    fullline "$(jq -cn --arg s "$sha" --argjson p "$([ "$how" = push ] && echo true || echo false)" --arg r "nothing was tested: ${out:0:600}" \
      '{kind: "run", push: $p, sha: $s, state: "error", reason: $r, exit: null, cases: [], pushed: null}')"
    return
  }
  packget test.cache cm 2>/dev/null || cm=''; if [ -n "${FULLNOCACHE:-}" ] || [ "$cm" = manifest ]; then l=''; rc=1; else fullwait l suitereuse "$wt" "$sha"; rc=$?; fi
  if [ $rc = 2 ]; then
    git worktree remove --force "$wt" 2>/dev/null; rm -rf "$wt".*
    fullline "$(jq -cn --arg s "$sha" --argjson p "$([ "$how" = push ] && echo true || echo false)" --arg r "nothing was tested: the worktree of ${sha:0:12} could not be put back on it after the changed-tests selection" \
      '{kind: "run", push: $p, sha: $s, state: "error", reason: $r, exit: null, cases: [], pushed: null}')"
    return
  elif [ $rc = 3 ]; then
    # A pass of every file on this very commit (a release-prep's, or an earlier run's): nothing runs.
    rc=0; reused=$(jq -c '{sha, time, ran: [], kept: (.files | length), machine}' <<<"$l")
    echo "conveyor: full-test: reuses the green run of $(jq -r .time <<<"$l") on ${sha:0:12}; no test runs"
  else
    # Its tests start: their start, mode and files at once go to the marker, for its line of $WHOLERUNS (wholerun(); a stop's, fullstop()).
    st0=$(clock) ao=$([ "$CONVEYOR_SUITE_MODE" = parallel ] && echo "${CONVEYOR_SUITE_AT_ONCE:-}" || echo 1)
    jq -c --arg t "$st0" --arg md "$CONVEYOR_SUITE_MODE" --arg at "$ao" '. + {suiteStarted: $t, mode: $md, atOnce: ($at | tonumber? // null)}' "$FULLTEST.running" > "$FULLTEST.running.new" 2>/dev/null && mv -f "$FULLTEST.running.new" "$FULLTEST.running"
    lim=$(fulllimit) # the first pass's limit, sized from the last whole run, not the card's testTimeout (lib/fulllimit.sh)
    if [ $rc = 0 ]; then echo "conveyor: full-test: reruns the files that failed or changed since the suite run on $(jq -r '.sha[0:12]' <<<"$l") ($(wc -l < "$wt.files") listed) and reuses its other passes"
      CONVEYOR_SUITE_FILES=$wt.files scoped TEST_TIMEOUT "$lim" fullcached "$wt" "$sha"; rc=$?
    # Only a run of every file is timed whole (suiterec()): none that the test cache kept a file off (<worktree>.cached), or FULLHELD did.
    else l=''; t0=$EPOCHSECONDS; scoped TEST_TIMEOUT "$lim" fullcached "$wt" "$sha"; rc=$?; [ -s "$wt.cached" ] || [ -n "$FULLHELD" ] || wall=$(fullwall "$t0" "$rc"); fi
    suiterec "$wt" full "$sha" "$wall" "$(fullyield "$wt.yield")" # its yieldSec so far, which the Tests page shows
    reused=$(suitekeep "$wt" "$sha" "$rc" "$([ "$how" = push ] && echo 'push landed' || echo 'full test')" "$l") && [ -n "$reused" ] || reused=null
    # A run of some files only whose results could not be kept proves nothing of the others: it is no pass.
    [ -z "$l" ] || [ "$reused" != null ] || [ $rc != 0 ] || { rc=1; echo "conveyor: full-test: the rerun's results could not be read, so the passes of $(jq -r '.sha[0:12]' <<<"$l") are not reused"; }
    pg=$(suiteprog "$wt") # the suite's counts, before a failed case's run alone starts a new log folder
  fi
  if [ $rc = 0 ]; then
    [ "$how" != push ] || fullwait pushed fullpush "$sha" "$c" "$n"
  else
    state=failed; f=$(testfails "$wt.test" "$rc" test.full) || f='{"files":[]}'
    # A file kept from the reused run passed: each case run alone is told so, as of a file that passed in this run.
    [ -z "$l" ] || f=$(jq -c --slurpfile l <(printf '%s' "$l") --rawfile run "$wt.files" '$l[0] as $l | .passed = ((.passed // []) + ([$l.files | to_entries[] | select(.value == "ok") | .key] - ($run | split("\n"))))' <<<"$f")
    # Each case run alone below runs in this worktree and starts a new log folder: the suite's counts are kept first.
    unrun=$(fullunrun "$wt" "$sha" "$f") || { unrun=null; echo "conveyor: full-test: the files that did not run could not be read"; }
    jq -c --slurpfile p <(suiteprog "$wt") --slurpfile u <(printf '%s' "$unrun") '. + {counts: $p[0], unrun: $u[0]}' "$FULLTEST.running" > "$FULLTEST.running.new" 2>/dev/null && mv -f "$FULLTEST.running.new" "$FULLTEST.running"
    # A pass stopped at its time limit (124) is cut (fullcut(), #2719): its cases not run are counted, and no case runs again.
    if [ $rc = 124 ]; then state='cut'; cut=$(fullcut "$wt" "$3" "$f" "$lim") || cut=null; cases=$(jq -c '.cases // []' <<<"$cut")
    else # each failed case under its own file (lib/fulllimit.sh)
      [ -z "$FULLHELD" ] || { out=$(fullnamed "$wt" "$3" "$f") && f=$out && hs=$(fullheld "$wt" "$3" "$f"); } || hs='[]'
      fullwait cases fullown "$wt" "$sha" "$3" "$f" || { cases='[]' hs='[]'; }
    fi
    # Push landed pushes a red run whose every failed case passed its one rerun (flaky, on the flaky-test record):
    # the code passed, only the run did not (#1079 item 1). The run's state is flaky. Not when a file did not run
    # (notRun of testfails()): bug, a file that could not start for want of temp space was pushed unrun.
    # A failure in a file of FULLHELD holds no push either (fullheld()), but the run stays failed.
    if [ "$how" = push ] && jq -e '(.notRun // []) == []' <<<"$f" > /dev/null 2>&1 && jq -e --argjson h "$hs" '. + $h != [] and all(.verdict == "flaky")' <<<"$cases" > /dev/null 2>&1; then
      [ "$hs" != '[]' ] || state=flaky
      fullwait pushed fullpush "$sha" "$c" "$n"
    fi
    cases=$(jq -c --argjson h "$hs" '. + $h' <<<"$cases")
  fi
  # The logs of a cut run stay until the next run starts: they say which files it did not get to (suitegot(), lib/pushanyway.sh).
  ys=$(fullyield "$wt.yield"); git worktree remove --force "$wt" 2>/dev/null; [ "$state" = cut ] || rm -rf "$wt".*
  # Each failed case neither flaky nor confirmed as a code bug (fulljudge()) filed no issue: the line lists it.
  un=$(jq -c '[.[] | select(.verdict != "flaky" and .verdict != "fix") | {case, line, why}]' <<<"$cases") || un='[]'
  nu=$(jq length <<<"$un")
  [ "$nu" = 0 ] || echo "conveyor: full-test: $nu $([ "$nu" = 1 ] && echo 'failure not confirmed as a code bug' || echo 'failures not confirmed as code bugs'): no issue filed"
  local left
  left=$(jq '[.[].leftOutBatch // empty] | unique | length' <<<"$cases")
  [ "$left" = 0 ] || echo "conveyor: full-test: $left $([ "$left" = 1 ] && echo batch || echo batches) left out at the limit of $FULL_FIX_LIMIT new issues"
  fullline "$(jq -cn --arg s "$sha" --argjson p "$([ "$how" = push ] && echo true || echo false)" --arg st "$state" --argjson rc "$rc" --slurpfile c <(printf '%s' "$cases") --argjson pu "$pushed" --slurpfile u <(printf '%s' "$reused") --argjson un "$un" --argjson ys "$ys" --slurpfile cut <(printf '%s' "$cut") --slurpfile unrun <(printf '%s' "$unrun") --arg t0 "$st0" \
    '$c[0] as $c | $u[0] as $u | {kind: "run", push: $p, sha: $s, state: $st, exit: $rc, cases: $c, pushed: $pu, reused: $u, unconfirmed: $un, yieldSec: $ys,
      started: (if $t0 == "" then null else $t0 end)} +($cut[0] | if type == "object" then {reason, notRun} else {} end) + (if $st == "failed" then {unrun: $unrun[0]} else {} end)')"
  # Its line of the whole-suite runs, when its tests ran: a red run whose every failed case was judged flaky passed, as a
  # release's does; a pass cut at its time limit (cut) is stopped, not failed, as its cases not run proved nothing.
  [ -z "$st0" ] || wholerun "full test" "" "$sha" "$(case $state in passed | flaky) echo passed ;; cut) echo stopped ;; *) echo failed ;; esac)" "$st0" "$pg" "$cases" \
    "$CONVEYOR_SUITE_MODE" "$ao" || echo "conveyor: full-test: its line of $WHOLERUNS could not be written"
}
# One run of a unit ({file, case}) alone in <worktree>: every other file of the run (<testfails()>) listed as passed,
# and the case as the one to run of its file (a `fail` line; a unit with no case, its file whole), so a command that
# reads the list runs that alone. Prints passed, failed, timeout or killed. The command is the pack's test.full, or
# <field> (the whole test on main's: test.main).
fullalone() { # <worktree> <testfails() of the run> <unit> [field]
  local rc
  # Each run again starts from the tree of the commit tested, not the tree the suite's run or the run before left: a
  # host's runner that writes a quarantine row when a file runs past its budget skips that file on its next run in
  # that tree, so no rerun of it could pass. Tracked files go back to the commit and untracked ones are removed; the
  # ignored ones (the linked dependencies, worktree.setup's output) stay. On a box, hosttests() does it there.
  [ "${SH_KIND:-local}" != local ] || { git -C "$1" reset -q --hard && git -C "$1" clean -fdq; } || return 1
  # The unit goes in a file, not an argument: a case of a long name can pass Linux's 128 KiB limit of one argument.
  jq -r --slurpfile u <(printf '%s' "$3") '[$u[0]] as $us
    | ([.passed[]?, .files[]?.file, .okcases[]?.file, .passcases[]?.file, (.timeout.file // empty)] | unique - [$us[].file] | .[] | "pass\t\(.)"),
    ($us[] | if .case != null then "fail\t\(.file)\t\([.case] | @tsv)" elif .file != null then "fail\t\(.file)" else empty end)' <<<"$2" > "$1.rerun" || return 1
  # A box's suite runs it there (lib/suitehost.sh hosttests()); each run keeps the Git directory's files (lib/gitkeep.sh).
  if [ "${SH_KIND:-local}" != local ]; then hosttests "$1" "${4:-test.full}" alone; else fullgitrun "$1" tests "$1" "${4:-test.full}" alone; fi; rc=$?
  case $rc in 0) echo passed ;; 124) echo timeout ;; *) if [ "$rc" -gt 128 ]; then echo killed; else echo failed; fi ;; esac
}
# Each failed case of a red run, judged (above): prints them as a JSON array. With <release> (release-prep's red suite,
# commands/release-prep.sh: "release <version>"), a flaky entry's source is "<release> <commit>", and a case that failed
# its rerun is a verdict failed, which blocks the release: no fix card is filed and no declined line written. Each
# case's one rerun of a release is a pass its record names as it begins (rerun: {round, case, since, judged: the failed
# cases whose rerun has ended, total: the failed cases}; relrec(), commands/release-prep.sh), so the snapshot shows that
# pass's progress, not the suite's counts (suites(), lib/snapshot.sh). The record names no pass while the logs in the
# worktree are another's: before each pass and at the end, rerun is null. In parallel mode, the reruns of different
# cases go side by side first, and the record names no case (fullside()). No rerun waits for the machine's load, and
# the failed cases never run again together first: each case runs again alone one time (#2740).
fulljudge() { # <worktree> <commit> <command> <testfails() of the run> [release]
  local wt=$1 sha=$2 u us name runs outside code why cause x v issue reused out=() fix=() run="the full test suite" n judged=0 side='' k=0 l r
  [ -z "${5:-}" ] || run="the suite run of $5"
  us=$(fullunits "$3" "$4")
  n=$(grep -c . <<<"$us")
  # On a suite machine the reruns stay one at a time (the owner's choice, conveyor/README.md): hosttests()
  # (lib/suitehost.sh) runs each in the one checkout there, so two at once would overwrite each other's results.
  [ "${CONVEYOR_SUITE_MODE:-}" != parallel ] || [ "${SH_KIND:-local}" != local ] || { side=$wt.alone; fullside "$wt" "$sha" "$4" "$us" "$n" "${5:-}"; }
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    name=$(jq -r .name <<<"$u"); runs=(); outside=(); code=''; k=$((k + 1))
    if [ -n "$side" ]; then l=$(fullsideread "$side/$k.runs")
    else
      # The pass before's logs go before this pass is named, so no pass is named beside another's logs.
      [ -z "${5:-}" ] || { relrec '.rerun = null'; rm -rf "$wt.testlog" "$wt.test"
        relrec --argjson p "$k" --argjson j "$judged" --argjson n "$n" --arg c "$name" '.rerun = {round: $p, case: $c, since: (now | todate), judged: $j, total: $n}'; }
      l=$(fullonce "$wt" "$4" "$u" "${5:-}")
    fi
    while IFS=$'\t' read -r r v; do
      [ -n "$r" ] || continue
      runs+=("$r")
      case $v in
        '') ;;
        code|"not known:"*) code=$v ;;
        *) outside+=("$v") ;;
      esac
    done <<<"$l"
    judged=$((judged + 1))
    why=''; issue=null; reused=false
    if [ ${#outside[@]} = 0 ] && [ -z "$code" ]; then
      v=flaky; why="failed in $run, passed its one rerun"
      # A file stopped at its time limit in the run (testfails() ownLimit or timeout) that then passes hung from the
      # run's load, not from its own code (#1880): in a release only, it goes on no flaky-test record, which would keep it
      # off card test steps. A full test run (no <release>) still records it, as conveyor/README.md promises.
      if [ -n "${5:-}" ] && jq -e --argjson u "$u" 'IN(.ownLimit[]?, .timeout.file; $u.file)' <<<"$4" > /dev/null 2>&1; then
        why+="; it ran past its time limit only under the load of $run, so it is not on the flaky-test record"
      else
        flaky "${5:-full test} ${sha:0:12}" "$(jq -cn --arg c "$name" --arg n "$why" '[{case: $c, note: $n}]')" >/dev/null 2>&1 || why+="; the flaky-test record could not be written"
      fi
    elif [ -n "${5:-}" ]; then
      v=failed; why="failed in $run and in its one rerun too, so it blocks the release"
      [ -n "$code" ] || why+="; outside the code: $(printf '%s\n' "${outside[@]}" | sort -u | paste -sd';' - | sed 's/;/; /g')"
    elif [[ $code == "not known:"* ]]; then
      v=unconfirmed; why=$code
    elif [ -z "$code" ]; then
      v=declined; why="outside the code: $(printf '%s\n' "${outside[@]}" | sort -u | paste -sd';' - | sed 's/;/; /g')"
      declined "full-test-${sha:0:12}" 0 code "$why" "$name: $(jq -r '.line // "failed"' <<<"$u")" 2>/dev/null || why+="; the declined list could not be written"
    # A repeat failure can need a fix even when it predates every landing.
    elif ! cause=$(fullcause "$sha" "$4" "$u") || [[ $cause == "not known:"* ]]; then
      v=unconfirmed; why=$cause
    else
      # Filed after the loop, batched by area with the run's other confirmed cases (fullfix()).
      v=fix; fix+=("$(jq -c --arg c "$cause" '{case: .name, line: (.line // "the file failed naming no case"), runs: $ARGS.positional, cause: $c}' --args "${runs[@]}" <<<"$u")")
    fi
    out+=("$(jq -c --arg v "$v" --arg why "$why" --argjson i "${issue:-null}" --argjson re "${reused:-false}" \
      '{case: .name, file: .own, line, runs: $ARGS.positional, verdict: $v, why: (if $why == "" then null else $why end), issue: $i, reused: $re}' --args "${runs[@]}" <<<"$u")")
  done <<<"$us"
  [ -z "${5:-}" ] || relrec '.rerun = null'; [ -z "$side" ] || rm -rf "$side"
  # Each fix case takes its area, issue, reused and why from its batch; one fullfix() gave nothing for files no issue.
  x='[]'; [ ${#fix[@]} = 0 ] || { printf '%s\n' "${fix[@]}" > "$wt.fix" && x=$(fullfix "$sha" "$wt.fix") && jq -e arrays <<<"$x" > /dev/null || x='[]'; }
  printf '%s\n' "${out[@]}" | jq -cs --slurpfile f <(printf '%s' "$x") '($f[0] | INDEX(.case)) as $i
    | map(if .verdict == "fix" then . + (($i[.case] // {area: null, issue: null, reused: false, why: "its issue could not be filed"}) | del(.case)) else . end)'
}
# Name a likely landing when the case passes at origin. Distinguish a failed comparison from a case that fails there.
fullcause() { # <commit> <testfails() of the run> <unit>
  local a x c n base before=() landed=() bwt=$CARDS/fulltest/base out r t f
  for a in "refs/remotes/$REMOTE/$BRANCH" "$(pushed)"; do
    [ -z "$a" ] || ! x=$(git rev-parse -q --verify "$a^{commit}" 2>/dev/null) || before+=("$x")
  done
  local unnamed="It fails on the commit that is on GitHub. No landed card can be named as the cause."
  local unpushed="It fails on an unpushed commit with no landed card. No landed card can be named as the cause."
  [ ${#before[@]} != 0 ] || { echo "not known: no commit on GitHub to compare"; return; }
  local ahead
  ahead=$(git rev-list "$1" --not "${before[@]}") || { echo "not known: could not list commits ahead of GitHub"; return; }
  [ -n "$ahead" ] || { echo "$unnamed"; return; }
  out=$(set -o pipefail; stdb ask lines cards | jq -rs --rawfile in <(printf '%s' "$ahead") '
    (map(select(.step == "landed")) | INDEX(.sha)) as $l | ($in | split("\n"))[]
    | select($l[.]) | "\(.) \($l[.].card) \($l[.].issue)"') || { echo "not known: could not read the landed cards"; return; }
  [ -n "$out" ] || { echo "$unpushed"; return; }
  mapfile -t landed <<<"$out"
  base=$(git merge-base "$1" "${before[0]}" 2>/dev/null) \
    || { echo "not known: could not find the base commit on GitHub"; return; }
  out=$({ git worktree remove --force "$bwt" 2>/dev/null; rm -rf "$bwt" "$bwt".*; git worktree prune
    git worktree add -q --detach "$bwt" "$base" && deps "$bwt"; } 2>&1 < /dev/null) \
    || { echo "not known: the case could not be run alone at origin's ${base:0:12}, before the landed commits: ${out:0:300}"; return; }
  r=$(fullonce "$bwt" "$2" "$3")
  git worktree remove --force "$bwt" 2>/dev/null; rm -rf "$bwt".*
  case $r in
    $'failed\tcode') echo "$unnamed"; return ;;
    $'passed\t') ;;
    *) echo "not known: could not compare the case at origin's ${base:0:12}: ${r#*$'\t'}"; return ;;
  esac
  f=$(jq -r '.file' <<<"$3"); t=''
  [ -z "$f" ] || t=$(git log --format=%H "$base..$1" -- "$f" 2>/dev/null | while read -r x; do printf '%s\n' "${landed[@]}" | grep -m 1 "^$x " && break; done)
  if [ -n "$t" ]; then x="the newest of them that changed $f"; else t=${landed[0]}; x="the newest of them; none changed ${f:-its file}"; fi
  read -r a c n <<<"$t"
  echo "a landed commit plausibly caused it (it passes alone at origin's ${base:0:12}, before them): $(git log -1 --format='%h %s' "$a" 2>/dev/null) (card $c, #$n), $x"
}
# The names of <commit>'s README.md sections ("## " headings), one a line. A
# heading is no line the trace (reltrace(), commands/release-prep.sh) checks, so a heading of the model's own could carry
# a claim no source makes into the notes.
relsections() { # <commit>
  git show "$1:README.md" 2>/dev/null | sed -nE 's/^##[[:space:]]+(.*[^[:space:]])[[:space:]]*$/\1/p'
}
# With no README sections and no style text, there are no names to check. Otherwise return 0 when every heading
# of the draft <file> (a line that starts with "#", whatever its level, but the title "# <version>")
# names a README section of <commit>, or, with the pack's release.notesStyle (relstyle(), lib/relstyle.sh), is text
# the style file holds: a heading of the project's own layout, which the model did not make up; else 1, with why on stdout.
# The style file can name the version with a word of its own ("# Release VERSION" for the draft's "# Release 1.1.0"):
# a heading that holds <version> passes too when the file holds it with a placeholder in each place of the version:
# a word in capitals (VERSION, X.Y.Z) or a word in <> or {} (<version>, {version}). A word in small letters or a
# number (another version) is the file's own text, not a placeholder; every other word of the heading must still be
# the file's.
# The extended regular expression a style file must match for the heading <heading> (relheadsrefuse()): each character
# special in it escaped, and each place of <version> in it that is the version alone (no digit, nor a dot and a digit,
# right before or after it) the placeholder <placeholder>. Where that place starts or ends the heading, the placeholder
# must not be the start of a longer word of the file (a letter, digit or "_" after it). Bugs: "# Compatible with
# 1.1.0" passed on the file's "Compatible with Ubuntu" (its U) and "Compatible with WIN_11" (its WIN), and "# Release
# 1.1.0 for 11.1.0" was refused, as the 1.1.0 in 11.1.0 was replaced too.
relheadpat() { # <heading> <version> <placeholder>
  local l=$1 pre out='' esc='s/[].[\*^$+?(){}|]/\\&/g'
  while [ -n "$2" ] && [[ $l == *"$2"* ]]; do
    pre=${l%%"$2"*}; l=${l#*"$2"}
    if [[ $pre =~ [0-9]\.?$ || $l =~ ^\.?[0-9] ]]; then out+=$(sed "$esc" <<<"$pre$2")
    else
      out+=$(sed "$esc" <<<"$pre")
      [ -n "$out$pre" ] || out='(^|[^A-Za-z0-9_])'
      out+=$3; [ -n "$l" ] || out+='([^A-Za-z0-9_]|$)'
    fi
  done
  out+=$(sed "$esc" <<<"$l"); printf '%s\n' "$out"
}
relheadsrefuse() { # <commit> <file> <version>
  local h s secs l k='' p='([A-Z][A-Z._-]*|<[A-Za-z._-]+>|\{[A-Za-z._-]+\})'
  secs=$(relsections "$1")
  s=$(relstyle "$1") || { echo "$s"; return 1; }
  [ -n "$secs$s" ] || return 0
  h=$(grep -E '^#' "$2" | grep -vxE "#[[:space:]]+${3//./\\.}[[:space:]]*" | sed -E 's/^#+[[:space:]]*(.*[^[:space:]])[[:space:]]*$/\1/' \
    | grep -vxFf <(printf '%s\n' "$secs") || [ $? = 1 ]) || { echo "the draft's headings could not be read"; return 1; }
  if [ -n "$s" ]; then
    while IFS= read -r l; do
      [ -z "$l" ] || grep -qF -- "$l" <<<"$s" \
        || { [ -n "$3" ] && [[ $l == *"$3"* ]] && grep -qE -- "$(relheadpat "$l" "$3" "$p")" <<<"$s"; } \
        || k+=$l$'\n'
    done <<<"$h"
    h=${k%$'\n'}
  fi
  [ -z "$h" ] || { echo "the draft has headings that name no section of the README${s:+ and are not in the file of release.notesStyle}:$(paste -sd ';' - <<<"$h")"; return 1; }
}
# `release-run stop` (commands/release-prep.sh). The run under way ended: its record's pid and every process of the run (relreap()). Only a pid that runs
# conveyor.sh is taken, so a record left by a run that died names no other process. A process of the run relreap cannot
# see still holds the release lock as it ends: the run's release-prep, whose bash carries no mark ps can read (export
# changes no process's own environment) and which leaves the tree of the record's pid once that pid has ended, ends
# on the TERM through its trap (relsig()). The stop waits for the lock, so a release-prep started next is not refused. It
# writes the record only holding the lock (the run's own end and the next run write it holding it too), and only while
# the record is still the stopped run's (its pid and start): a run started once the lock was free has its own record,
# which is never marked stopped.
# 1: the lock is still held 10 s on (relreap's time for a TERM; with the stop's own reap, within the Board's 30 s); the
# record is left as it is, its suite on a box is not stopped, and the snapshot shows the run stopped once the lock is free.
# 1 too when the run's suite on a box is not stopped as the record became another run's (hoststop()).
# 3: the run is stopped, but its deployment test can go on on GitHub (relstopdeploy(), lib/reldeploy.sh).
# With <version>: 1, and nothing stopped, when the run under way, or the run that waits, is of another version, so a
# late Stop of a run that ended never stops a run of another version started after it. A run of the same version
# started after it is stopped: the version is all the check reads.
# With <since> (the Board's Stop, sent while the panel shows the wait): only the wait of the run that began then ends
# (relstopwaiting()), never a run under way, as relfixes() may have started the suite before the stop arrived.
releasestop() { # [<version> | <since>]
  [[ ${1:-} != *T* ]] || { relstopwaiting "$1"; return; }
  local p s v b lk='' rc=1 hs=2 ds=0 dt r want=${1:-} lf=$CARDS/release/lock
  ! relstopbeside "$want" || lf=$CARDS/release/prep.lock # the release-prep beside a release: its own record and lock (lib/reldeploy.sh)
  # The pid, start, version and name of the box whose suite's run the stop ends (HOSTLIVE) from one read of the record,
  # so they are all of one run.
  r=$(jq -er 'select((.ended == null or .coverage == "running") and (.pid | numbers)) | "\(.pid)\t\(.since)\t\(.version)\t\(('"$HOSTLIVE"' | .name // "its box") // "")"' "$RELRUN" 2>/dev/null) \
    && IFS=$'\t' read -r p s v b <<<"$r" \
    && kill -0 "$p" 2>/dev/null && ps -o args= -p "$p" 2>/dev/null | grep -q 'conveyor\.sh' || { relstopwaiting "$want"; return; }
  [ -z "$want" ] || [ "$v" = "$want" ] || { echo "conveyor: release-run stop: the release run under way is of $v, not $want; nothing stopped" >&2; return 1; }
  relreap "$p" "$p"
  dt=$(jq -r --argjson p "$p" --arg s "$s" 'select(.pid == $p and .since == $s) | .deploy | objects | select(.status == "running") | "its deployment test on GitHub (\(.workflow))"' "$RELRUN")
  { exec {lk}>>"$lf"; } 2>/dev/null && flock -w 10 "$lk" && rc=0
  # The run's suite on a box stopped only holding the lock, and only while its record is still the run's: a release-prep
  # started next takes the lock before it writes its own record and machine, and may start its own suite on the same box,
  # which a stop without the lock could end (its record read before the new one was written).
  [ $rc != 0 ] || { hoststop "$p" "$s"; hs=$?; }
  # .counts: the suite's counts while its failed cases run alone, which the run's own end takes into the record; the
  # stop does the same, as the snapshot does for a run that ended with no record of it (lib/snapshot.sh suites()). A run
  # whose end relsuite() wrote before its coverage map (coverage: "running") keeps that end, and its state is the one that
  # end holds (endState: refused when the suite's status could not be posted): only the map is stopped.
  # A run stopped in its suite gets its line of the whole-suite runs, stopped, before its end is written (wholegone()).
  [ $rc != 0 ] || wholegone release "$(jq -c --argjson p "$p" --arg s "$s" 'select(.pid == $p and .since == $s)' "$RELRUN" 2>/dev/null)" \
    || echo "conveyor: release-run stop: its line of $WHOLERUNS could not be written" >&2
  [ $rc != 0 ] || relrec --argjson p "$p" --arg s "$s" --arg t "$(clock)" 'if .pid != $p or .since != $s then .
    elif .ended != null then '"$RELCOVOFF"' | .reasons += ["the coverage map was stopped by the owner"]
    else . + (.counts // {}) | del(.counts, .coverage) | .state = "stopped" | .ended = $t | .reasons = ["stopped by the owner"] end'
  [ $rc != 0 ] || relstopdeploy "$p" "$s" || ds=3
  [ -z "$lk" ] || exec {lk}>&-
  # Not the lock, but another run's record: that run took the lock once this one's processes had let it go.
  [ $rc = 0 ] || jq -e --argjson p "$p" --arg s "$s" '.pid != $p or .since != $s' "$RELRUN" > /dev/null 2>&1 || { echo "conveyor: release-run stop: the run is stopped, but a process of it still holds $lf; release-prep and release are refused until it ends${b:+, and the suite of the run on $b is not stopped}${dt:+, and $dt is not cancelled}" >&2; return 1; }
  # No stop sent to the box (no lock, or the record was by then another run's): the run that took the lock may run its
  # own suite there, which a stop could end, so the stopped run's suite may still run there.
  [ -z "$b" ] || [ $hs != 2 ] || { echo "conveyor: release-run stop: the release run of $v is stopped, but not its suite's run on $b: a release run started next took $lf and may run its own suite there; the suite's run of $v there goes on until it ends, or until a release run's checkout on $b stops it" >&2; return 1; }
  echo "conveyor: release-run: the release run of $v is stopped"
  [ $rc = 0 ] || [ -z "$dt" ] || { echo "conveyor: release-run stop: $dt is not cancelled, as another release run took $lf: cancel it on GitHub" >&2; ds=3; }
  return "$ds"
}
# A release-prep of another version that waits on its notes card (state waiting, notes.card: a record an older engine
# left, as release-prep starts no notes card now) is refused (1): a run of <version> would replace that record
# (relstart(), commands/release-prep.sh) with the wait never ended, so `release-run stop` ends the wait first
# (relstopwaiting()). One an older relfixes() marked restarted and let go is refused until that run has written its own
# record. A closed card holds it too: the record's fixes entry says closed only as of the last pass that read it.
relother() { # <command name> <version>
  local o
  o=$(jq -r --arg v "$2" 'select(.step == "release-prep" and .state == "waiting" and (.ended | type) == "string" and (.notes.card | type) == "string"
    and .version != $v)
    | if .restarted == null then "release-prep \(.version) waits on notes card \(.notes.card), and a run of \($v) would end that wait; nothing run: `conveyor.sh release-run stop` ends it first"
      else "release-prep \(.version) starts again, as its notes card \(.notes.card) has landed, and a run of \($v) would take its place; nothing run: run it again once that run has started" end' "$RELRUN" 2>/dev/null)
  [ -z "$o" ] || { echo "conveyor: $1: $o" >&2; return 1; }
}
# A release-prep that waits on its notes card (state waiting, notes.card: a record an older engine left, relother()) has
# no process to end: `release-run stop` (releasestop(), above) marks its record stopped, and the other versions can run.
# The card is not closed (`conveyor.sh shut` closes it) and may still land. Only a record that waits, was not
# started again and is still the one read, and only holding the release lock (as relfixes() does). 2: no run is under
# way and none waits; 1: the lock is held 10 s on, or the record changed before the lock was taken (relfixes() started
# the run again, or another run began), or the run that waits is not of <version>, when one is given: nothing stopped.
# With <since>: only the wait of the run that began then; 1 when the record is no longer that wait (a run that began
# after it is never stopped). A red run (state failed, not started again) waits on its fix cards (relfixes()) the same
# way, and is stopped the same way, whether or not its record lists them yet (its fixes are read only now and then):
# the release limit on the pick (rellimit(), lib/pick.sh) then ends, and its cards stay open. Its record keeps state
# failed, with waitStopped (the time of the stop) in place of state stopped: `release --anyway` goes over only a failed
# release-prep's suite (relstart(), commands/release-prep.sh), and the Board's Release anyway the same.
relstopwaiting() { # [<version> | <since>]
  local r s v c st lk='' rc=1 hs='[]' lr cs ce
  r=$(jq -ce 'select((.ended | type) == "string" and .restarted == null and .waitStopped == null
    and (.state == "waiting" and (.notes.card | type) == "string" or .state == "failed"))' "$RELRUN" 2>/dev/null) \
    || { [[ ${1:-} == *T* ]] || { echo "conveyor: release-run stop: no release run is under way; nothing stopped" >&2; return 2; }; r=null; }
  s=$(jq -r .since <<<"$r") || { echo "conveyor: release-run stop: $RELRUN could not be read; nothing stopped" >&2; return 1; }
  [[ ${1:-} != *T* ]] || [ "$s" = "$1" ] \
    || { echo "conveyor: release-run stop: the release run that began at $1 no longer waits on its notes card (it started again, or another run began); nothing stopped" >&2; return 1; }
  v=$(jq -r .version <<<"$r") && c=$(jq -r 'if .notes.card | type == "string" then "notes card \(.notes.card)" else "its fix cards" end' <<<"$r") && st=$(jq -r .state <<<"$r") \
    || { echo "conveyor: release-run stop: $RELRUN could not be read; nothing stopped" >&2; return 1; }
  [ -z "${1:-}" ] || [[ $1 == *T* ]] || [ "$v" = "$1" ] || { echo "conveyor: release-run stop: the release run that waits is of $v, not $1; nothing stopped" >&2; return 1; }
  { exec {lk}>>"$CARDS/release/lock"; } 2>/dev/null && flock -w 10 "$lk" && rc=0
  if [ $rc = 0 ] && ! lr=$(jq -ce --arg s "$s" --arg st "$st" 'select(.since == $s and .state == $st and .restarted == null and .waitStopped == null)' "$RELRUN" 2>/dev/null); then
    exec {lk}>&-
    echo "conveyor: release-run stop: the release run of $v no longer waits on $c (it started again, or another run began); nothing stopped" >&2; return 1
  fi
  if [ $rc = 0 ] && jq -e '.state == "failed" and (.held | type == "object" and .reason == "commit") and any(.fixes[]?; .issue != null and has("ids") and .state == "landed")' <<<"$lr" > /dev/null 2>&1; then
    if cs=$(stdb ask lines cards 2>/dev/null) && ce=$(endedrecs 2>/dev/null); then
      hs=$(relheldsplits "$lr" "$ce"$'\n'"$cs") || { exec {lk}>&-; echo "conveyor: release-run stop: could not check held split fixes for release $v; nothing stopped" >&2; return 1; }
    else
      exec {lk}>&-
      echo "conveyor: release-run stop: could not read card records to check held split fixes for release $v; nothing stopped" >&2; return 1
    fi
  fi
  [ $rc != 0 ] || relrec --arg t "$(clock)" --argjson hs "$hs" 'if .state == "failed" then .waitStopped = $t
    | if (.held | type == "object" and .reason == "commit") then
        .held = null | (if .fixes | type == "array" then .fixes |= map(if .issue != null and has("ids") and .state == "landed" and (.issue | IN($hs[])) then {issue, state: "closed"} else . end) else . end)
      else . end
    else .state = "stopped" | .ended = $t | .reasons = ["stopped by the owner"] end' || rc=1
  [ -z "$lk" ] || exec {lk}>&-
  [ $rc = 0 ] || { echo "conveyor: release-run stop: the record of release $v could not be written; the run still waits on $c, and starts again by itself" >&2; return 1; }
  echo "conveyor: release-run: the release run of $v no longer waits on $c, and does not start again by itself; \`conveyor.sh shut\` closes a card"
}
# The fix cards of a red release run: the issues, and the cards with no GitHub issue (rules.releaseissues false: `conveyor.sh card
# --release`, cardnew(), lib/testaction.sh; their fixes entry has card and ids in place of issue), whose body has the line `Release fix: <version>` for the version of
# the failed release-prep in $CARDS/release/run.json (commands/release-prep.sh): every open one whenever it was filed,
# and any one filed, landed or closed after that run started. An issue
# the Board's File on GitHub filed from a landed one of those cards (cardissue(): filed in its entry) is not a fix of its own. The
# record's fixes lists them by number, each with its state: landed (a card of it landed, or each part of
# its split, whose cards are its ids), open, or closed (closed with no landed card). When there is at least one, each one has landed and no card in the card records is open, it starts
# `release-run prep <version>` (its record's by: "fixes landed") once, or `release-run <version>`, the suite then the
# release, when a full release-run started the red run (its record's full): the red record's restarted says when. A fix
# closed with no landed card holds the run, and fixes names it. So does a landed fix whose commit is not yet in the
# commit release-prep would run the suite on (relhead(), lib/push.sh: the remote's head, or that of LANDING with Merge PR
# release): a push still owed, or a pull request of Land as pr not merged. The record is read, and the issues and
# card records with it, before the release lock is taken; the record is written only while this holds that lock, and
# only when the record is still that red run's. The lock is then let go, and `release-run prep` takes it as from the
# Board; that write and the start are made in one hold of the machine's lock (relfixgo()). The loop (`serve`) calls it
# once every UPKEEPGAP seconds, a job beside the cards.
# A release-prep that waits on its notes card (state waiting: a record an older engine left, relother()) is not read:
# release-prep runs the suite with no wait on its notes, so nothing starts that run again. Each write sets fixesRead (epoch seconds). `relfixes
# record` (the release limit, rellimit(), lib/pick.sh) only writes fixes, fixesOwn and fixesRead: it waits up to 10 s for the
# lock, fails when that runs out, and never starts the run. A fix's landing is read from the card records and from the
# ended list (endedrecs(), lib/records.sh) both: one whose lines went to the archive is landed, not open or closed.
# When `gh issue list` fails while rules.releaseissues is false and the record's fixes list no GitHub issue, a warning
# is logged and local no-issue fix cards ($TACARDS) are still read; any other failure fails closed naming the step.
# The list itself, relfixlist(): its input the issues as gh gives them (number, body, createdAt, state), $s the run's
# start time (or its end on a record with no .since), $n a notes card (rellimit()'s, of a run that waits on one; ""
# here), $c the card records' lines, $t the Tests page's cards, $p the run record's last fixes; rellimit() reads it
# the same way. An open fix needs no time test; a landed or closed one is kept when filed after $s, when its
# landed/closed record (or, for a closed split, a part's landed/closed record) is dated after $s, or (for a closed one)
# when $p already lists it (not a landed split with ids; a close on GitHub with no card record is not dropped).
# fixesOwn (relfixown(), lib/relfix.sh): the closed fix issues the owner let start, so rellimit() can tell them from an outsider's.
# A red run whose wait the owner stopped (waitStopped: relstopwaiting()) never starts again by itself:
# a stop between the read and the lock (as the issues are read) is found again under the lock, and it does not restart;
# the fixes already read are still written, so the Board shows a fix that lands after the stop as landed. The loop reads
# it while a fix it lists can still land: open, or not landed with a card still on the belt (a fix issue closed, or
# deleted on GitHub and kept as closed by relkept(), whose card goes on), or not landed in the record with a landed
# card (the landing the record has not read yet); once none of these holds, it no longer reads it.
# onbelt: the card records' cards still on the belt, each as its lines, from the lines as `stdb ask lines cards` gives them.
RELFIXJQ='def relfixre($v): "(^|\\n)[ \\t]*Release fix:[ \\t]*" + ($v | gsub("\\."; "\\.")) + "[ \\t]*\\r?(\\n|$)";
  # Match a card record belonging to one of the split parts returned by splitparts($c; $t).
  def ispart($sp): (.card | IN($sp.cards[])) or ((.issue | type) == "number" and .issue > 0 and (.issue | IN($sp.filed[])));
  # The split time, parts (each entry id with all its card ids from TACARDS and picked records via PICKEDBYENTRY and SPLITIDS),
  # flattened card ids, and filed part issues of the split issue given, when it was not picked again after its split.
  def splitparts($c; $t): . as $n | [$c[] | select(.issue == $n and (.step | IN("split", "picked")))] | sort_by(.time) | last
    | select(.step == "split") | (.time // "") as $st | (.split.cards // []) as $k | (.split.filed // []) as $f
    | select(($k | type) == "array" and ($f | type) == "array" and ($k + $f) != [] and all($k[]; type == "string") and all($f[]; type == "number" and . > 0))
    | ($c | pickedbyentry) as $pk | [$k[] | {d: ., ids: sliceids($t; $pk)}] as $parts
    | {time: $st, parts: $parts, cards: ([$parts[].ids[]] | unique), filed: $f};
  # Landed card records with a commit belonging to split $sp.
  def splitlands($sp; $c): [$c[] | select(.step == "landed" and (.sha // "") != "" and ispart($sp))];
  # Landed record arrays for each part of $sp (slice cards and filed part issues).
  def partlands($sp; $l): ($sp.parts[] | .ids as $ids | [$l[] | select(.card | IN($ids[]))]),
    ($sp.filed[] | . as $f | [$l[] | select(.issue == $f)]);
  # Kept landed records per part of $sp: discard off-branch landings when a part has a commit on defaultBranch ($off).
  def splitkept($sp; $l; $off):
    def pick: if any(.[]; .sha | IN($off[]) | not) then map(select(.sha | IN($off[]) | not)) else . end;
    [partlands($sp; $l) | pick | .[]];
  # Landed SHAs offmain() must check for a split issue: only when a landing is after $s and a part has >1 distinct commit.
  def splitshas($c; $t; $s): splitparts($c; $t) as $sp | splitlands($sp; $c) as $l
    | select(any($l[]; (.time // "") > $s)) | partlands($sp; $l) | select((map(.sha) | unique | length) > 1) | .[].sha;
  # Whether the split issue given has a closed or commit-less landed part record after $s, or a kept landing after $s.
  def splitafter($c; $t; $s; $off): any(splitparts($c; $t); . as $sp
    | any($c[]; ((.step == "closed") or (.step == "landed" and (.sha // "") == "")) and (.time // "") > $s and ispart($sp))
      or any(splitkept($sp; splitlands($sp; $c); $off)[]; (.time // "") > $s));
  def splitafter($c; $t; $s): splitafter($c; $t; $s; []);
  # The landed card ids, split time, filed part issues and slice card ids of the split issue given, when it was not
  # picked again after its split, each part landed with a commit and at least one kept landing landed after $s.
  def splitlanded($c; $t; $s; $off): splitparts($c; $t) as $sp | splitlands($sp; $c) as $l
    | select(all($sp.parts[]; any(.ids[]; IN($l[].card))) and all($sp.filed[]; IN($l[].issue)))
    | select(all($c[] | select(ispart($sp));
        (.step | IN("closed", "split") | not) and (.step != "grown" or .result == "kept") and (.step != "landed" or (.sha // "") != "")))
    | splitkept($sp; $l; $off) as $kept | select(any($kept[]; (.time // "") > $s))
    | {ids: ($kept | map(.card) | unique), time: $sp.time, filed: $sp.filed, cards: $sp.cards};
  def relfixentries($v; $s; $n; $c; $t; $p; $live; $off; sp): ($c | map(select(.step == "landed") | .issue)) as $landed
  | ($c | map(select(.step == "landed" and (.time // "") > $s) | .issue)) as $landedAfter
  | ($c | map(select(.step == "closed" and (.time // "") > $s) | .issue)) as $closedAfter
  | ($p | map(select(type == "object" and ((.state == "landed" and has("ids")) | not)) | .issue | numbers)) as $prevIssues
  | ($p | map(select(type == "object" and .issue == null) | .card | strings)) as $prevCards
  | relfixre($v) as $re | ($t | map(.filed | numbers)) as $filed
  | ([.[] | select(((.body // "") | test($re)) and (.number | IN($filed[]) | not))
    | (if $live != null and .state == "CLOSED" and (.number | IN($landed[]) | not) and (.number | IN($live[]))
        then ([.number | sp][0] // null) else null end) as $sp
    | (if .number | IN($landed[]) then {issue: .number, state: "landed"}
        elif .state == "OPEN" then {issue: .number, state: "open"}
        elif $sp != null then {issue: .number, state: "landed", split: ($sp + {keep: (.createdAt > $s or (.number | IN($closedAfter[], $prevIssues[])) or (.number | splitafter($c; $t; $s; $off)))})}
        else {issue: .number, state: "closed"} end) as $x
    | select($x.state == "open" or .createdAt > $s or ($x.state == "landed" and ($sp != null or ($x.issue | IN($landedAfter[])))) or ($x.state == "closed" and (($x.issue | IN($closedAfter[])) or ($x.issue | IN($prevIssues[])) or ($x.issue | splitafter($c; $t; $s; $off)))))
    | $x] | sort_by(.issue))
  + ([$t[] | select(if $n != "" then .id == $n else ((.body // "") | test($re)) end)
    | ([.id, .card, (.was // [])[]] | map(select(. != null))) as $ids | (.card // .id) as $now
    | {issue: null, card: .id, ids: $ids, state: (if any($c[]; .step == "landed" and (.card | IN($ids[]))) then "landed"
        elif any($c[]; .step == "closed" and .card == $now) then "closed" else "open" end)} as $x
    | select($n != "" or $x.state == "open" or .time > $s
        or ($x.state == "landed" and any($c[]; .step == "landed" and (.card | IN($ids[])) and (.time // "") > $s))
        or ($x.state == "closed" and (any($c[]; .step == "closed" and .card == $now and (.time // "") > $s) or ($x.card | IN($prevCards[])))))
    | $x] | sort_by(.card));
  def relfixlist($v; $s; $n; $c; $t; $p): relfixentries($v; $s; $n; $c; $t; $p; null; []; empty);'
RELFIXJQ="$PICKEDBYENTRY $SPLITIDS $RELFIXJQ"' def onbelt: '"$CARDGROUPS"'
    | map(select(any(.[]; .step | IN("filed", "landed", "closed", "blocked")) | not));'
# Trim a step's stderr file to one concise line (up to 300 chars) and report the failing relfixes() step.
relfixerr() { # <stderr file> [fallback msg]
  local m
  m=$(tr '\r\n' '  ' < "$1" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/[[:space:]]\{2,\}/ /g')
  [ -n "$m" ] || m=${2:-}
  printf '%s' "${m:0:300}"
}
relfixfail() { # <version> <step> <stderr file> [fallback msg]
  local m
  m=$(relfixerr "$3" "${4:-}"); rm -f "$3"
  echo "conveyor: the fix cards of release $1's failed suite could not be read ($2${m:+: $m})" >&2
  return 1
}
relfixes() { # [record]
  local f=$CARDS/release/run.json r v s fs is='[]' live='[]' cs ce fx own ct busy sha lab hd miss='' why='' held=null rec=${1:-} ef tc='[]' rc=0 m='' hs='[]' br='' off='' shas=''
  r=$(jq -ce 'select(.kind == "release" and (.step | IN("release-prep", "release")) and .state == "failed"
    and (.ended | type) == "string" and .restarted == null)' "$f" 2>/dev/null) || return 0
  # A record whose wait the owner stopped never starts again by itself: the loop's look reads it only before its first
  # read (no fixesRead) or while a fix it lists can still land (above); card records that cannot be read leave it to
  # the read, which says so. `relfixes record` reads it each time.
  # A fix kept as not landed whose card has a landed line (the card records or the ended list, as relfixlist() reads
  # them) is read once more: its card left the belt as it landed, and only that read writes it landed.
  if [ -z "$rec" ]; then
    case $(jq -r 'if .waitStopped != null and (.fixesRead | type) == "number" then if any(.fixes[]?; .state == "open") or ((.held | type == "object" and .reason == "commit") and any(.fixes[]?; .issue != null and has("ids") and .state == "landed")) then "read" elif any(.fixes[]?; .state != "landed") then "check" else "done" end else "read" end' <<<"$r") in
      done) return 0 ;;
      check)
        if cs=$(stdb ask lines cards 2>/dev/null) && ce=$(endedrecs); then
          printf '%s\n%s' "$ce" "$cs" | jq -se --argjson r "$r" "$RELFIXJQ"'[onbelt[] | {issue: .[0].issue, card: .[0].card}] as $b | [.[] | select(.step == "landed")] as $l
            | any($r.fixes[]?; . as $x | .state != "landed" and any($b[], $l[]; ($x.issue != null and .issue == $x.issue) or (.card | IN(($x.ids // [])[]))))' > /dev/null
          [ $? != 1 ] || return 0
        fi ;;
    esac
  fi
  v=$(jq -r .version <<<"$r") && s=$(jq -r .since <<<"$r") && fs=$(jq -r '.since // .ended' <<<"$r") || return 1
  ef=$(mktemp) || { echo "conveyor: the fix cards of release $v's failed suite could not be read (mktemp)" >&2; return 1; }
  names 2>"$ef" || { relfixfail "$v" names "$ef"; return 1; }
  ct=$(ctl 2>"$ef") || { relfixfail "$v" ctl "$ef"; return 1; }
  rc=0; is=$(gh_run --timeout 60 issue list --state all --limit 1000 --json number,body,createdAt,state --search "\"Release fix: $v\" in:body" < /dev/null 2>"$ef") || rc=$?
  if [ "$rc" != 0 ]; then
    [ "$rc" = 124 ] && m='timed out after 60 s' || m="exit $rc"
    if jq -e '.rules.releaseissues == false' <<<"$ct" > /dev/null \
      && jq -e '.fixes == null or ((.fixes | type) == "array" and all(.fixes[]; type == "object" and .issue == null))' <<<"$r" > /dev/null; then
      m=$(relfixerr "$ef" "$m")
      echo "conveyor: warning: gh issue list failed for release $v ($m); rules.releaseissues is false with no GitHub fix issues, reading local fix cards" >&2
      is='[]'
    else
      relfixfail "$v" 'gh issue list' "$ef" "$m"; return 1
    fi
  fi
  is=$(relkept "$v" "$fs" "$is" "$(jq -c '.fixes // []' <<<"$r")" 2>"$ef") || { relfixfail "$v" relkept "$ef"; return 1; }
  [ ! -s "$ef" ] || cat "$ef" >&2
  # Issues whose live body still carries `Release fix: <version>` before relfixtexts() restores an approved copy;
  # deleted issues carry only saved text from relkept() and are excluded.
  if jq -e '.waitStopped == null' <<<"$r" > /dev/null; then
    live=$(jq -c --arg v "$v" "$RELFIXJQ"'relfixre($v) as $re | [.[] | select(.deleted != true and ((.body // "") | test($re))) | .number]' <<<"$is" 2>"$ef") || { relfixfail "$v" 'live release fix lines' "$ef"; return 1; }
  else
    live='null'
  fi
  is=$(relfixtexts "$is" 2>"$ef") || { relfixfail "$v" relfixtexts "$ef"; return 1; }
  cs=$(stdb ask lines cards 2>"$ef") || { relfixfail "$v" stdb "$ef"; return 1; }
  ce=$(endedrecs 2>"$ef") || { relfixfail "$v" endedrecs "$ef"; return 1; }
  ce=$ce$'\n'$cs
  # Read TACARDS after relkept() and relfixtexts() so a fix card filed during a GitHub lookup holds the restart.
  tc=$(reltacards 2>"$ef") || { relfixfail "$v" TACARDS "$ef"; return 1; }
  if [ "$live" != null ] && [[ $ce == *'"split"'* ]]; then
    shas=$(jq -r --arg s "$fs" --argjson live "$live" --slurpfile c <(printf '%s' "$ce") --slurpfile t <(printf '%s' "$tc") "$RELFIXJQ"'
      ($c | map(select(.step == "landed") | .issue)) as $landed | ($t[0] // [] | map(.filed | numbers)) as $filed
      | [.[] | select(.state == "CLOSED" and (.number | IN($live[])) and (.number | IN($landed[], $filed[]) | not))
        | .number | splitshas($c; $t[0] // []; $s)] | unique[]' <<<"$is" 2>"$ef") || { relfixfail "$v" offmain "$ef"; return 1; }
    if [ -n "$shas" ]; then
      br=$(branchtip "$BRANCH" 2>"$ef") || { relfixfail "$v" offmain "$ef"; return 1; }
      off=$(offmain "$br" <<<"$shas" 2>"$ef") || { relfixfail "$v" offmain "$ef"; return 1; }
    fi
  fi
  fx=$(jq -c --arg v "$v" --arg s "$fs" --arg n "" --argjson live "$live" --argjson p "$(jq -c '.fixes // []' <<<"$r")" --slurpfile c <(printf '%s' "$ce") --slurpfile t <(printf '%s' "$tc") --rawfile off <(printf '%s' "$off") \
    "$RELFIXJQ"'($off | split("\n") - [""]) as $off | relfixentries($v; $s; $n; $c; $t[0] // []; $p; $live; $off; splitlanded($c; $t[0] // []; $s; $off))' <<<"$is" 2>"$ef") || { relfixfail "$v" relfixlist "$ef"; return 1; }
  if [ "$live" != null ]; then
    fx=$(relfixsplit "$fx" "$ef") || { relfixfail "$v" relfixsplit "$ef"; return 1; }
  elif jq -e '(.held | type == "object" and .reason == "commit")' <<<"$r" > /dev/null; then
    hs=$(relheldsplits "$r" "$ce" 2>"$ef") || { relfixfail "$v" relheldsplits "$ef"; return 1; }
    fx=$(jq -c --argjson p "$(jq -c '.fixes // []' <<<"$r")" --argjson hs "$hs" '([$p[] | select(.issue != null and has("ids") and .state == "landed" and (.issue | IN($hs[]) | not)) | {key: (.issue | tostring), value: .}] | from_entries) as $keep
      | map(if .issue != null and .state == "closed" and $keep[.issue | tostring] != null then $keep[.issue | tostring] else . end)' <<<"$fx" 2>"$ef") || { relfixfail "$v" relheldsplits "$ef"; return 1; }
  fi
  own=$(relfixown "$fx" "$ct" 2>"$ef") || { relfixfail "$v" relfixown "$ef"; return 1; }
  busy=$(printf '%s' "$cs" | jq -s "$RELFIXJQ"'onbelt | length > 0' 2>"$ef") || { relfixfail "$v" onbelt "$ef"; return 1; }
  rm -f "$ef"
  # A landed fix whose commit the suite would not run on yet holds the run: busy. Asked only when nothing else holds
  # it, as relhead() fetches; a remote that cannot be read holds it too. That hold is the record's held (relfixgo()):
  # the commit relhead() gave (null when unread) and each fix commit it lacks; why names each fix and its commit.
  if [ -z "$rec" ] && [ "$busy" = false ] && jq -e '.waitStopped == null' <<<"$r" > /dev/null && jq -e 'length > 0 and all(.[]; .state == "landed")' <<<"$fx" > /dev/null; then
    hd=$(relhead 2>/dev/null) || { hd=''; busy=true; }
    while IFS=$'\t' read -r sha lab; do
      [ -n "$hd" ] && [ -n "$sha" ] && git merge-base --is-ancestor "$sha" "$hd" 2>/dev/null && continue
      busy=true; [ -z "$sha" ] || miss+=$sha$'\n'; sha=${sha:0:12}; why+="${why:+, }$lab (${sha:-no commit id})"
    done < <(printf '%s' "$ce" | jq -r --argjson x "$fx" '($x | map(.issue | numbers)) as $l | ($x | map(.ids // [] | .[])) as $k | select(.step == "landed" and ((.issue | IN($l[])) or (.card | IN($k[]))))
      | "\(.sha // "")\t\(if .issue | IN($l[]) then "#\(.issue)" else .card end)"')
    [ "$busy" = false ] || held=$(jq -cn --arg h "$hd" --arg m "$miss" '{reason: "commit", head: (if $h == "" then null else $h end), missing: ($m | split("\n") | map(select(. != "")))}') || return 1
  fi
  # The mark and the start in one hold of the machine's lock, and neither while a restart of the machine's Conveyor
  # waits (restarting(), lib/pick.sh): machine-restart's go (restartgo(), lib/machine.sh) reads each project's release
  # lock and restarts the service under that same lock, so a run is seen there or starts only after the restart, and
  # the restart never ends the loop between the mark and the run's start (a mark with no run, which nothing starts
  # again). `relfixes record` starts no run, and with no host file there is no machine's Conveyor to restart.
  if [ -n "$rec" ] || nohost; then relfixgo "$f" "$r" "$s" "$v" "$fx" "$own" "$busy" "$rec" "$held" "$why" "$hs"
  else mlocked relfixgo "$f" "$r" "$s" "$v" "$fx" "$own" "$busy" "$rec" "$held" "$why" "$hs"; fi
}
# <held>: the hold for a fix commit relfixes() found ({reason, head, missing}), or null. Written as the record's held in
# the write of fixes, with looks: 1, or one more than the held it replaces. A write that sets restarted takes it off; a
# look that holds for another reason or none sets it to null; `relfixes record` leaves it as it is, or null when there is
# none. So a record of this engine always has held, and the watcher (pylib/foreman/watch_jq.py) reads a record
# with no held as an older engine's. A look that writes nothing (a restart
# of the machine's Conveyor waits, the release lock held) counts no look. Each look that writes it prints why.
relfixgo() { # <record file> <record> <since> <version> <fixes> <fixesOwn> <busy> <record mode> <held> <why> [heldSplit]
  local f=$1 r=$2 s=$3 v=$4 fx=$5 own=$6 busy=$7 rec=$8 h=${9:-null} why=${10:-} hs=${11:-[]} lk go=''; { declare -F relrunjq > /dev/null || . "${BASH_SOURCE[0]%/*}/relrun.sh"; } || return 1 # relrunjq(): the record <f> written under its own lock
  if [ -z "$rec" ] && ! nohost && restarting > /dev/null; then
    echo "conveyor: a restart of the machine's Conveyor waits: release $v's failed suite is looked at again after it" >&2; return 0
  fi
  { exec {lk}>>"$CARDS/release/lock"; } 2>/dev/null || return 1
  if [ -n "$rec" ]; then flock -w 10 "$lk" || { exec {lk}>&-; return 1; }; else flock -n "$lk" || { exec {lk}>&-; return 0; }; fi
  go=$(relrunjq --print --arg s "$s" --arg st "$(jq -r .state <<<"$r")" --argjson x "$fx" --argjson o "$own" --argjson b "$busy" --arg t "$(clock)" --arg rec "$rec" --argjson h "$h" --argjson hs "$hs" 'select(.since == $s and .state == $st and .restarted == null)
    | (.fixes // []) as $prev
    | (if (.held | type == "object" and .reason == "commit") then $hs else [] end) as $hs
    | ([$prev[] | select(.issue != null and has("ids") and .state == "landed" and (.issue | IN($hs[]) | not)) | {key: (.issue | tostring), value: .}] | from_entries) as $keep
    | (if .waitStopped != null then $x | map(if .issue != null and .state == "closed" and $keep[.issue | tostring] != null then $keep[.issue | tostring]
        elif .issue != null and has("ids") and ((.issue | IN($hs[])) or (.issue as $n | any($prev[]; .issue == $n and .state == "landed") | not)) then {issue, state: "closed"} else . end) else $x end) as $fx
    | .fixes = $fx | .fixesOwn = $o | .fixesRead = (now | floor) | if $rec == "" and .waitStopped == null and $fx != [] and all($fx[]; .state == "landed") and ($b | not) then .restarted = $t else . end
    | if $rec != "" then .held //= null elif .restarted != null then del(.held) elif $h == null or .waitStopped != null then .held = null
      else .held = $h + {looks: (.held | if type == "object" and .reason == "commit" and (.looks | type) == "number" then .looks + 1 else 1 end)} end') || go=''
  exec {lk}>&-
  [ -z "$rec" ] || return 0
  if [ "$h" != null ] && jq -e '.held.reason == "commit"' <<<"${go:-null}" > /dev/null 2>&1; then
    echo "conveyor: release-prep $v does not start again yet: the commit the suite would run on ($(jq -r '.head // "not read" | .[0:12]' <<<"$h")) does not hold ${why:-the commits of its fix cards}; looked at again in $UPKEEPGAP s" >&2
    return 0
  fi
  [ -n "$(jq -r '.restarted // empty' <<<"${go:-null}")" ] || return 0
  # A red run a full `release-run` started (its record's full, relstart()) starts again full: the suite, then the
  # release, with no --anyway, so each refusal of release stays. Any other one (prep, or an older engine's record with
  # no full) starts release-prep alone.
  local how=(prep) then=''
  if jq -e '.full == true' <<<"$r" > /dev/null 2>&1; then how=() then=", then release $v once its suite passes"; fi
  echo "conveyor: each fix card of release $v's failed suite has landed ($(jq -r 'map(if .issue == null then .card else "#\(.issue)" end) | join(", ")' <<<"$fx")): release-prep $v starts again$then" >&2
  # 4>&-: the machine's lock (mlocked(), lib/pick.sh) is not the run's to keep.
  CONVEYOR_RELEASE_BY='fixes landed' bash "$HERE/conveyor.sh" release-run "${how[@]}" "$v" < /dev/null 4>&- && return
  # The release-run was refused and started nothing (the lock was held a moment, as by a `release-run stop`): the mark
  # is taken off the record it left as it was, so the next pass starts the run again and a stop can end its wait;
  # marked, the run would never start.
  { exec {lk}>>"$CARDS/release/lock"; } 2>/dev/null && flock -w 10 "$lk" \
    && relrunjq --arg s "$s" --arg t "$(jq -r .restarted <<<"$go")" 'if .since == $s and .restarted == $t then .restarted = null else . end'
  [ -z "$lk" ] || exec {lk}>&-
  return 1
}
