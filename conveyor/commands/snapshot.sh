# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh snapshot [--fresh|--times]`: the snapshot the Board reads, built by pylib.snapshot (snapbuild), sourced by
# conveyor.sh.
# A reader prints the kept snapshot (KEPT, <state>/snapshot.json) at once and builds nothing. Its first four fields are
# snapshotAt (when the build that made it began, UTC), snapshotAge (its age in seconds as it is printed),
# recordsNewer (the card records changed after that build began: snapprint) and controlNewer (the control record
# changed after that build began); then, while a build since has failed, snapshotFailed {since, error} (snapfailed). The Board,
# /units and every watcher read the snapshot again and again: each built its own, and on a long history one build took
# a minute, with 12 to 35 of them running at once, so no reader got one before it stopped waiting.
# When an input changed after that build began (a record line, the retried lines, the control record, the files the
# stream watches beside them (watch.py STATE_FILES, but for foreman-notes: each print reads it), a card's live record or a proof run's, a card begun or ended, the
# issues list the stream keeps or the loop's, ISSUES, the read time of an empty one, ISSUESREAD, the test map or its run's progress (watch.py MAP_FILES),
# the pack, the map file the project keeps itself, the release run's record: snapinputs) or the kept snapshot is SNAPOLD seconds old
# (what counts on the clock alone, and an issues list asked of GitHub), the reader starts the writer in the background.
# The writer is one process a project (it holds KEPT.lock while it builds; a second one finds it held and ends): it
# builds, writes the new snapshot beside KEPT, dates it when its build began and renames it into place, so a reader
# never reads half a file; then it builds again while an input changed meanwhile, at most once every SNAPGAP seconds.
# A writer started on the clock alone builds nothing while the kept snapshot is still what a build would make
# (snapsame): it dates KEPT when it looked, so snapshotAt and snapshotAge then count from that look.
# With no kept snapshot yet, and with --fresh (a caller that needs the view after its own change, as a test does; the
# loop's process ending changes no input, and snapprint reads it at each print), the snapshot is built here, under the same lock,
# kept and printed. A call that waited for the lock prints the build another call began after this one asked (its
# asked marker still there: a build that took its pid for gone removed it), and makes none of its own: the calls that
# came while one build ran make one build between them, after it. One never prints a build that began before it
# asked: that build can have read the records before the change its caller made (#1101). A call with no --fresh (it
# found no kept snapshot) that waited for the lock prints the snapshot the build it waited for kept, whenever that build
# began, as any reader does: a build of its own after the wait ran past the feed's time limit (watch.py
# SNAPSHOT_LIMIT) when one build takes most of it, and was killed (#2863).
# A build with no `watch` feed (GITHUB unset) reads GitHub's answers, and the Claude usage readings the guard reads,
# from SNAPGH, asked (github(), lib/issues.sh; guardread()) before the lock is taken: a slow GitHub then never holds
# the lock, and with it every other writer (the stream's, which has its own GitHub folder), until it answers. One
# call asks at a time (SNAPGH.lock), and a call asks nothing when another one asked after it began (--fresh) or after
# the kept snapshot's build began (the writer): two calls for one rebuild ask GitHub once.
KEPT=$ST/snapshot.json SNAPOLD=30 SNAPGAP=5 SNAPIDLE=300 SNAPGH=$ST/snapgh KEPTREAD=$ST/snapshot.json.records
# The stage times of each build that ends (snaptimesadd): one JSON line a build in SNAPTIMES, its last SNAPTIMESKEEP kept.
# A build the live feed kills at its limit gets its line from the feed, with the stages it finished (snaptime's
# CONVEYOR_SNAPSTAGES file). Both write with times_add (pylib/snapshot/facts.py), which reads SNAPTIMESKEEP from this
# file: keep it set once, to a number. snaptimesadd runs it as pylib.snapshot.facts by PYMOD (lib/records.sh) on argv:
# the state folder, then the lines; it exits 1 when they are not written.
# SNAPT holds this build's stages in microseconds, SNAPT0 when it began (EPOCHREALTIME, its decimal mark taken out).
# SNAPSTAGES: the stages of a line, in the order snaptimesadd writes them and snaptimesprint prints them.
SNAPTIMES=$KEPT.times SNAPTIMESKEEP=500 SNAPT0=''
SNAPSTAGES='lockWait gap github facts records python rows archive tests pricing history parts write publish total'
declare -A SNAPT=()
# The Foreman's notes on blocked cards (snapprint); NOTELEASE is the same as commands/foreman-note.sh's.
NOTES=$ST/foreman-notes NOTELEASE=300
SNAPLIBS='slots prompts control preset views snapshot issues pick testrun push flaky fulltest relskip testaction testdebug suiteplan patternscan testfiles testrules survey lane run machine install setup'
. "$HERE/lib/triage.sh" || exit 1
times=''
case ${2-} in
  '') fresh='' ;;
  --fresh) fresh=1 ;;
  --times) fresh='' times=1 ;;
  *) echo "usage: conveyor.sh snapshot [--fresh|--times]" >&2; exit 2 ;;
esac
# Whether an input of the kept snapshot changed after its build began (KEPT's time is when that build began). The map's
# folder (M) counts by its own time as well as by its map files': a run's progress file that is removed (mapend(), as
# `testmap stop` ends a build) is newer than nothing, but its removal dates the folder. The host file (testTmpfs, read
# by spnow(), lib/suiteplan.sh) and the suite's timings (SUITERUNS, lib/testlist.sh) are named here as those files
# name them: their libs are not loaded yet. The test actions' records and output (TESTACTS, lib/paths.sh: a suite
# plan's progress) count too. Of the test actions' folder, its files count but not the folder's own time or neverloads, which
# the build itself writes (testfiles.sh), so a build would make the next one due. GitHub's limit (GHLIMIT, health's
# reason while it lasts) and the benchmark runs file (bench/swe/runs.jsonl, the bench part's runsKey: `bench swe runs
# archive` changes it alone) count too. `bench swe runs delete` of the last run removes runs.jsonl: a runs file there
# or not as it was when the kept build began (KEPTRUNS, 1 or 0, which snapkeep keeps with the snapshot) makes it due.
# With no such line (an older engine's build), the benchmark folder (sw) counts by its own time as M does. Bug: it
# always did, and a build that wrote the benchmark's versions.json there (putversions(), pylib/snapshot/bench.py)
# made the next build due. Of the benchmark folder's files, board.json counts too: a running benchmark rewrites it at
# each task (swe_live(), bench/swe.sh), and the build reads it but never writes it. Bug: with KEPTRUNS set it did not,
# and the Benchmarks tab showed the task before until the kept snapshot was SNAPOLD old.
# The pack (M/project.json: its test.map, say), the map file the project keeps itself (KEPTMAP: the one the kept build
# read, as snapkeep names it) and the release run's record (release/run.json, which `release-run stop` writes alone) count
# too: each is edited in place, which dates no folder. So do the release hold (RELHOLD, lib/push.sh: relhold() writes
# in place the version of the run that holds it, which relwait() reads) and the flaky-test record (FLAKY, lib/flaky.sh:
# flakyreopened() writes it in a GitHub ask, only when it changed), which flakyput() replaces with a rename: that dates
# only the state folder, which is no input. Both are named as SUITERUNS is. KEPTMAP and KEPTRUNS are read with a
# builtin: no program more on a read. KEPTMAP's second line is 1 or 0: the map file there or not as the kept build
# began; there or not now as it was not makes the snapshot due, as KEPTRUNS does for runs.jsonl (no such line: an
# older engine's build). Bug: a map file removed outside .conveyor dates no folder that counts, so the Board kept the
# old map until the kept snapshot was SNAPOLD old.
KEPTMAP=$KEPT.map KEPTRUNS=$KEPT.runs
snapinputs() {
  local M=$MAIN/.conveyor ta=$TESTACTS sw=$ST/bench/swe mp='' me='' own=() rw='' swd=()
  local f=("$STATE" "$RETRIED" "$CONTROL" "$ST/pushed" "$ST/limit.jsonl" "$ST/maintest.json" "$ST/loop.json" "$ISSUES" "$ISSUESREAD" "$CARDS" "$CARDS/mainrun" "$M"
    "$HOST" "${STATE%/*}/suiteruns.jsonl" "${STATE%/*}/flaky.json" "${STATE%/*}/release.hold" "$ta" "$M/project.json" "$CARDS/release/run.json" "$GHLIMIT" "$sw")
  { { read -r mp && { read -r me || :; }; } < "$KEPTMAP"; } 2>/dev/null
  if [ -n "$mp" ]; then
    case $me in
      1) [ -e "$mp" ] || return 0 ;;
      0) [ ! -e "$mp" ] || return 0 ;;
    esac
    f+=("$mp"); own=(-o -path "$mp")
  fi
  { read -r rw < "$KEPTRUNS"; } 2>/dev/null
  case $rw in
    1) [ -e "$sw/runs.jsonl" ] || return 0; swd=(! -path "$sw") ;;
    0) [ ! -e "$sw/runs.jsonl" ] || return 0; swd=(! -path "$sw") ;;
  esac
  [ -z "$GITHUB" ] || f+=("$GITHUB/issues")
  [ -n "$(find "${f[@]}" -maxdepth 1 \( ! -path "$CARDS/*" ! -path "$M/*" ! -path "$ta" ! -path "$ta/neverloads*" ! -path "$sw/*" "${swd[@]}" -o -path "$CARDS/mainrun" -o -name '*.live' \
    -o -path "$sw/runs.jsonl" -o -path "$sw/board.json" -o -path "$M/test-map.json" -o -path "$M/test-map.run.json" -o -path "$M/test-map.build.json" -o -path "$M/project.json" -o -path "$CARDS/release/run.json" "${own[@]}" \) \
    -newer "$KEPT" -print -quit 2>/dev/null)" ]
}
snapdue() { snapinputs || ! p_newer "$KEPT" "$SNAPOLD"; }
# GitHub's answers the next build reads (the feed's, or SNAPGH as snapask() asked them), with the landing pull request
# as prsync() brought it to GitHub's state ($LANDPR: snapask() runs it, and health reads it), as one sum, then the
# oldest readAt of the issues (none: -). KEPT.gh holds the kept snapshot's (snapkeep takes it before the build reads
# them) and is dated when that build ended. Each issue's readAt (openissues(), lib/issues.sh: when that read began, the
# last key of the issue) is left out of the sum: it is new on every ask, so with it the answers were never the same and
# an idle belt was built again on the clock alone (snapsame, which reads the oldest readAt apart). $LANDPR is not an
# input file (snapinputs): prsync() writes it at each ask, the same or not.
# A *.new file is left out: it is an answer still being written (`conveyor.sh github` moves it into place), which the
# build does not read.
snapghsum() {
  local f a=() s r
  for f in "${GITHUB:-$SNAPGH}"/*; do [[ $f = *.new ]] || [ ! -f "$f" ] || a+=("$f"); done
  s=$({ [ "${#a[@]}" = 0 ] || cat -- "${a[@]}" 2>/dev/null; cat -- "$LANDPR" 2>/dev/null; } | sed 's/,"readAt":"[0-9T:Z-]*"}/}/g' | cksum)
  r=$({ [ "${#a[@]}" = 0 ] || cat -- "${a[@]}" 2>/dev/null; } | grep -o ',"readAt":"[0-9T:Z-]*"}' | LC_ALL=C sort)
  r=${r%%$'\n'*}; r=${r#,\"readAt\":\"}; r=${r%\"\}}; printf '%s %s\n' "$s" "${r:--}"
}
# The day files of the host file's records (dayfile(), pylib/snapshot/healthin.py), as one sum, when the host file sets
# the all-projects daily limit (dayUsd): health's machinedaywhy() reads them, and another project's loop writes its
# own, which no input of this build dates (snapinputs). The records are machinedaywhy()'s (projects(), lib/machine.sh),
# each in the state folder its own commands use (recordstate(), lib/records.sh). A sum of - with no such limit. The
# sum is followed by the local date, with or without that limit: health counts a day file only when it was written
# today (dayfile(), healthin.py), and the project's own daily limit (control rules dayusd) only today's spend
# (dayspent(), healthin.py), so after midnight the same files count for nothing. Bug: an idle snapshot kept
# yesterday's pause past midnight, first of the all-projects limit, then of the project's own limit.
snapdaysum() {
  local d=() l='' r m e st s=''
  ! nohost && jq -e '.dayUsd | numbers | select(. > 0)' "$HOST" > /dev/null 2>&1 \
    && { declare -F projects > /dev/null || . "$HERE/lib/machine.sh"; } && l=$(projects 2>/dev/null) || l=''
  [ -z "$l" ] || while IFS=$'\t' read -r r m e; do [ -n "$r" ] && st=$(recordstate "$m") && d+=("$st/cards.jsonl.day"); done <<<"$l"
  [ "${#d[@]}" = 0 ] || s=$(cat -- "${d[@]}" 2>/dev/null | cksum)
  printf '%s %(%F)T\n' "${s:--}" -1 # an empty sum is -: snapghsame's read would take a leading space out
}
# What KEPT.gh holds: GitHub's answers' sum (snapghsum), then the day files' (snapdaysum).
snapsums() { snapghsum; snapdaysum; }
# Whether GitHub's answers are still those of the kept snapshot's build (KEPT.gh), as snapsame reads them: the same sum,
# the same day files' sum and local day (snapdaysum, KEPT.gh's second line), and a read that began in the same second, or the kept
# build's read began in a later second than the last change of the card records, the retried lines and the control
# record. A build compares a readAt with a time of theirs (a resumed split's line: upnext.jq; a filed line: cards.py
# readat; a hold: records.py), so a later read can clear a hold while the answers are the same; once the kept read is
# past every such time, a later one changes nothing.
snapghsame() {
  local cur kept kd t=0 m a
  cur=$(snapghsum); { { read -r kept && { read -r kd || kd=''; }; } < "$KEPT.gh"; } 2>/dev/null || return 1
  [ "${cur% *}" = "${kept% *}" ] && [ "$(snapdaysum)" = "$kd" ] || return 1
  [ "${cur##* }" != "${kept##* }" ] || return 0
  # Both times as their 14 digits (YYYYMMDDhhmmss, UTC): a number, which no locale orders otherwise.
  a=${kept##* }; a=${a//[!0-9]/}; [[ $a =~ ^[0-9]{14}$ ]] || return 1
  while read -r m _; do [ "$m" -le "$t" ] || t=$m; done < <(p_mtimes "$STATE" "$RETRIED" "$CONTROL")
  m=$(export TZ=UTC; printf '%(%Y%m%d%H%M%S)T' "$t")
  [ "$a" -gt "$m" ]
}
# Whether the kept snapshot, due on the clock alone, is still what a build would make: GitHub answered the same as for
# its build and the host file's day files are the same (snapghsame, snapsums), no card runs (loop.json's cards; no loop.json: none runs here) and its build ended under SNAPIDLE seconds
# ago. Every other input is a file (snapinputs), and only a running card's times move much with the clock. A paused
# belt was built again every 30 s, up to 10 s of a core each on a long history (148 CPU s in 10 minutes, 2026-11-27).
# Not when a --fresh call waits (its asked marker): it gets a build. Not when the plugin-bugs.md the build read
# (KEPT.notes) changed after it: snapprint then gives only the notes whose lines it still holds, and a newer KEPT would
# give each as the file holds it now (a note filed or added).
# Not when KEPT is dated in an earlier local hour (each keep dates it now) while the pack's test-speed survey is on
# (surveyon(), lib/survey.sh): the survey's next date (surveystate()) moves at the end of its hour, with no input
# changed. With the survey off nothing of the snapshot moves at the hour, and the pack is read only then.
# Not when GitHub's limit (GHLIMIT, lib/ghlimit.sh) ended after KEPT's time: health's reason named it while it lasted,
# and its end changes no file (one jq, only while the file is there).
# Not when a ref of a remote (refs/remotes, or packed-refs, in main's git folder) is newer than KEPT: a push or fetch
# by hand moves only that, and the build reads it (atorigin(), lib/push.sh: queue.red leaves out a push fix whose
# commit origin holds). Bug: after `git push` by hand, the kept snapshot was redated with the stale queue.red.
snapsame() {
  local pf k on g
  g=$(git -C "$MAIN" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
    && [ -z "$(find "$g/refs/remotes" "$g/packed-refs" -newer "$KEPT" -print -quit 2>/dev/null)" ] \
    && read -r k _ < <(p_mtimes "$KEPT") \
    && { [ "$(printf '%(%Y%m%d%H)T' "$k")" = "$(printf '%(%Y%m%d%H)T' -1)" ] || { packget test.survey on && [ "$(surveyon "$on" 2>/dev/null)" = off ]; }; } \
    && { [ ! -e "$GHLIMIT" ] || [ "$(jq -r --argjson k "${k%%[.,]*}" '(.until | fromdateiso8601) as $u | $u > $k and $u <= now' "$GHLIMIT" 2>/dev/null)" != true ]; } \
    && p_newer "$KEPT.gh" "$SNAPIDLE" && snapghsame && ! compgen -G "$KEPT.*.asked" > /dev/null \
    && { ! { read -r pf < "$KEPT.notes"; } 2>/dev/null || [ -z "$pf" ] || [ ! "$pf" -nt "$KEPT" ]; } \
    && { [ ! -e "$ST/loop.json" ] || [ "$(jq -r '(.cards // []) | length' "$ST/loop.json" 2>/dev/null)" = 0 ]; }
}
# GitHub's answers and the guard's usage readings for the next build, asked outside the build lock into SNAPGH, when
# there is no `watch` feed: the build then reads them as a feed's (GITHUB set), and reading() asks nothing in it.
# SNAPGH/at is dated when the last asking began. <since> is a file: when the last asking began after it was dated,
# those answers serve and nothing is asked. The lock is waited for, or with nowait not: a call that finds another asking returns 3.
snapask() { # <since> [nowait]
  [ -z "$GITHUB" ] || return 0
  [ -d "$SNAPGH" ] || mkdir -p "$SNAPGH" || return 1
  # The control record read in this shell, not only in the subshell below: the build after it finds it kept
  # (ctlread's CTL_K), and does not check it again with a jq of its own (t_snapexec).
  local CTL_V; ctlread 2>/dev/null || :
  ( if [ -n "${2-}" ]; then flock -n 9 || exit 3; else flock -w 600 9 || { echo "conveyor: another call asked GitHub for 600 s" >&2; exit 1; }; fi
    [ ! "$SNAPGH/at" -nt "$1" ] || exit 0
    # What github() keeps (lib/issues.sh), but the label times (labelled) only when an open issue names the label
    # (BUILT): the snapshot reads them only then, and each question is a program or more a build (t_snapexec).
    local i; : > "$SNAPGH/at" || exit 1
    if i=$(openissues "$FIELDS" 2>/dev/null); then printf '%s\n' "$i" > "$SNAPGH/issues.new" && mv -f "$SNAPGH/issues.new" "$SNAPGH/issues"
      flakyreopened "$SNAPGH/issues" || : # a flaky issue open again: its kept closing time goes (lib/flaky.sh)
    else rm -f "$SNAPGH/issues"; fi
    queuedfarkeep "$SNAPGH" # the other repositories' issues the waiting cards with no GitHub issue name
    [[ $i != *"\"$BUILT\""* ]] || { labelled > "$SNAPGH/labelled.new" && mv -f "$SNAPGH/labelled.new" "$SNAPGH/labelled"; }
    local g=false r=false; ! ghok || g=true
    # Whether GitHub answers too (health's ghReached): the build reads SNAPGH as a feed, and a feed with no ghreach
    # reads as GitHub not reached. Health reads it only when signed in, so it is asked only then.
    [ "$g" = false ] || ! ghreach || r=true
    printf '%s\n' "$GHWHY" > "$SNAPGH/ghwhy.new" && mv -f "$SNAPGH/ghwhy.new" "$SNAPGH/ghwhy"
    echo "$g" > "$SNAPGH/gh.new" && mv -f "$SNAPGH/gh.new" "$SNAPGH/gh"
    echo "$r" > "$SNAPGH/ghreach.new" && mv -f "$SNAPGH/ghreach.new" "$SNAPGH/ghreach"
    # The landing pull request's state, as github() brings it: health skips prsync() under a feed (lib/views.sh), so a
    # Foreman polling snapshots with no Board would never see a merge on GitHub (t_prmergedsnap).
    prsync
    hostclis due >/dev/null 2>&1 || :
    local c CTL_V; if ctlread 2>/dev/null; then c=$CTL_V; else c=null; fi
    [ "$(jq -r '(.guard // .guard5h)' <<<"$c" 2>/dev/null)" = null ] || guardread "$c" ask > /dev/null 2>&1 || :
  ) 9>>"$SNAPGH.lock"
}
# One build (under the lock), put in place by a rename and dated when it began (KEPT.at, kept: one build at a time
# dates it, and a file removed is one program more each build, t_snapexec); GitHub as snapask() asked it.
# The asked marker of a --fresh call whose process is gone is removed first: a call killed at its caller's time limit
# (watch.py SNAPSHOT_LIMIT) left its marker, and nothing else removes it. kill -0 is a builtin, so a build with no
# such marker runs no program more. It also fails for a pid it may not signal (another user's): that call, with its
# marker gone, builds its own after this one.
# KEPT.notes names the Foreman's plugin-bugs.md the build read its priceNotes and repeatNotes from (SNAPNOTES, snapshot()), written in
# place as the build reads it (no program more): once that file is newer than KEPT, snapprint gives only those notes
# whose lines it still holds.
# KEPTREAD holds how many lines each card had in the copy of the card records the kept snapshot's build took
# (`<count>\t<card>`, one card a line: snapcopy keeps them with its copy, so a build never reads the whole records to
# count them), put in place after the rename and dated then, so it is newer than the snapshot it goes with
# (recordsnow reads it): a card's line past its count came after that build's copy, whatever time it was stamped with.
# A line that waited for the records' lock was stamped before the build began and appended after the build copied the
# records, so its time alone left it out of both. Counts, not the records' size: a rewrite (retry or stop, moveout();
# quarantine(), lib/views.sh) takes lines out before a line appended late, which a size then put before it, and
# retry and stop take out every line of a card, so each other card's lines keep their count. quarantine() sets one
# line of a card aside and keeps its others: when it was counted (the build's own check sets aside a bad line the count
# took), that card's count is over its lines, and as many of its next lines are read only by their time.
# A `watch` feed folder (feed) removed while the build ran (#2214) leaves the build with no GitHub answers read from it
# (ghReached false): that build is not put in place, and fails (a writer then ends). The folder and each file it held
# when the build began (had: `github` replaces each by a rename) are checked once the build ended. But for issues:
# `github` removes it when gh did not list them, from a feed still live, and a build that read none has no queue, as a
# build from that feed then has, so it is kept: watch.py's shutil.rmtree removes the files first and
# the folder last, so a folder still there can have lost ghreach before health read it, and a file still there was
# there for each read (the build is then whole, put in place even when the removal ends before the rename).
# snapfed <feed> [<file>...] -- true when the feed folder and each file named are still there (builtins only).
snapfed() { local f; [ -d "$1" ] || return 1; for f in "${@:2}"; do [ -e "$f" ] || return 1; done; }
# A build that fails is recorded in SNAPFAIL, one line {since, error}: since, when the kept snapshot's build began
# (KEPT's time, as snapshotAt gives it; null with no kept snapshot), and error, the first line the build wrote to
# stderr that is not blank and is no notice (KEPT.err, snapkeep; none: that the build exited <rc> with no message).
# The notices are pylib.snapshot's, which it gives on stderr, where the bash build gives them on SNAPSAY: that it is
# made from the whole card records (keptrows(), pylib/snapshot/rowsio.py), a set-aside record put back (qnote(),
# records.py), and the history not written (snaptail.py). A bad record line set aside (quarantine(), lib/views.sh, and
# records.py) is a notice of both builds, on stderr. snapprint gives it
# as snapshotFailed while it is newer than KEPT, so the Board and `foreman status` say why the snapshot they show is
# old (#2609: every build failed for an hour, and the Board showed the belt paused, as the last good snapshot said).
# A build that is kept removes it. Written whole and renamed into place: a reader never reads half a line.
SNAPFAIL=$KEPT.failed
snapfailed() { # <rc>
  local l e='' k since=''
  { while IFS= read -r l; do
      case $l in *[![:space:]]*) ;; *) continue ;; esac
      case $l in 'conveyor: the snapshot is being made '*'from the whole card records '*'; this one takes longer' \
        | 'conveyor: a set-aside record of card '* | 'conveyor: '*' is not a whole record of a known step (the check refused '*'); it is set aside in '* \
        | 'conveyor: cannot write '*'; the history the Board reads is the last one written' \
        | 'snaptimes '*) continue ;; esac
      e=$l; break
    done < "$KEPT.err"; } 2>/dev/null
  [ -n "$e" ] || e="the snapshot build exited $1 with no error message"
  SNAPWHY=$e
  [ ! -s "$KEPT" ] || { read -r k _ < <(p_mtimes "$KEPT") && since=$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' "${k%%[.,]*}"); }
  jq -nc --arg s "$since" --arg e "$e" '{since: (if $s == "" then null else $s end), error: $e}' > "$SNAPFAIL.new" \
    && mv -f "$SNAPFAIL.new" "$SNAPFAIL" || rm -f "$SNAPFAIL.new"
}
# snaptime <stage> <since>: adds the time from <since> (microseconds, as SNAPT0) to now to that stage of SNAPT. With
# CONVEYOR_SNAPSTAGES set (the live feed's run_snapshot, pylib/watch.py), the stages so far are written to the file it
# names as one line {<stage>: seconds} (snapstages): a build the feed kills at its limit never reaches snaptimesadd,
# and the feed's line for it (snapshot_timed_out) has the stages it finished.
snaptime() {
  local n=${EPOCHREALTIME/[.,]/} s; local -A py=()
  SNAPT[$1]=$((${SNAPT[$1]:-0} + 10#$n - 10#$2))
  [ -z "${CONVEYOR_SNAPSTAGES:-}" ] || { snapstages; printf '{%s}\n' "$s" > "$CONVEYOR_SNAPSTAGES"; } 2>/dev/null || :
}
# snapstages: into the caller's s, the stages of the caller's py (the Python build's, snappytimes) or else of SNAPT, as
# JSON members "<stage>":<seconds, 3 decimals>, each stage in its order and only a stage that ran.
snapstages() {
  local k v; s=''
  for k in lockWait gap github facts records python rows archive tests pricing history parts write publish total; do
    if [ -n "${py[$k]:-}" ]; then v=${py[$k]}
    elif [ -n "${SNAPT[$k]:-}" ]; then printf -v v '%d.%03d' $((SNAPT[$k] / 1000000)) $((SNAPT[$k] % 1000000 / 1000))
    else continue; fi
    s+="${s:+,}\"$k\":$v"
  done
}
# The Python build's stages (pylib/snapshot/assemble.py run(), with the fact times=1), from its one line of KEPT.err
# `snaptimes <stage>=<seconds, 3 decimals>...`, into snaptimesadd's py. Only those stages, each once, in that shape: any
# other line that starts so, or a second one, is said on stderr with its file and line, and no Python stage is kept.
# SNAPPYSTAGES: assemble.py's STAGES, the stages that line may give.
SNAPPYSTAGES=' records rows archive tests pricing history parts write '
snappytimes() {
  local l n=0 w ws at='' bad=''; local -A got=()
  { while IFS= read -r l; do
      n=$((n + 1)); [[ $l == 'snaptimes '* ]] || continue
      if [ -n "$at" ]; then bad="a second snaptimes line (the first is line $at)"; break; fi
      at=$n; read -ra ws <<<"${l#snaptimes }"
      for w in "${ws[@]}"; do
        [[ $w =~ ^([a-z]+)=([0-9]+\.[0-9]{3})$ ]] && [[ $SNAPPYSTAGES == *" ${BASH_REMATCH[1]} "* ]] && [ -z "${got[${BASH_REMATCH[1]}]:-}" ] \
          || { bad="not snaptimes <stage>=<seconds> of the stages$SNAPPYSTAGES each once: $w"; break 2; }
        got[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
      done
    done < "$KEPT.err"; } 2>/dev/null
  if [ -n "$bad" ]; then echo "conveyor: $KEPT.err line $n is $bad; the build's Python stage times are left out" >&2; return 0; fi
  for w in "${!got[@]}"; do py[$w]=${got[$w]}; done
}
# Appends this build's stage times to SNAPTIMES, under the build lock (snapkeep): {at (when it ended, UTC), pid, fresh,
# ok, why (the failure's reason, as snapfailed recorded it; null when ok), s: {<stage>: seconds}}, each stage in its
# order and only a stage that ran. total runs from SNAPT0 (the call's, or the writer's turn's, start) to now. Before it
# go the lines of builds the live feed killed while another build held the lock (snappending). times_add
# (pylib/snapshot/facts.py, run by PYMOD) writes them, the one place that cuts the file to its last SNAPTIMESKEEP lines.
snaptimesadd() { # <rc>
  local s l at pid=$BASHPID pend=() pl=(); local -A py=()
  snappytimes
  snaptime total "${SNAPT0:-${EPOCHREALTIME/[.,]/}}"
  snapstages
  at=$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' -1)
  l=$(jq -nc --arg at "$at" --argjson pid "$pid" --argjson fresh "$([ -n "$fresh" ] && echo true || echo false)" \
    --argjson ok "$([ "$1" = 0 ] && echo true || echo false)" --arg why "${SNAPWHY:-}" --argjson s "{$s}" \
    '{at: $at, pid: $pid, fresh: $fresh, ok: $ok, why: (if $ok then null else $why end), s: $s}') || return 0
  snappending; pl+=("$l")
  PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.snapshot.facts "$ST" "${pl[@]}" < /dev/null || return 0
  [ "${#pend[@]}" = 0 ] || rm -f -- "${pend[@]}"
}
# The lines the live feed left for builds it killed while another build held the lock (snapshot_timed_out,
# pylib/watch.py): SNAPTIMES.<group>.pending, each one line written whole. Into the caller's pl (the lines, to add) and
# pend (the files, to remove once added). Only a line of the feed's shape is taken: any other is said on stderr with its
# file and line and left out, and its file removed.
SNAPPENDRE='^\{"at":"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z","pid":-?[0-9]+,"fresh":false,"ok":false,"why":"timed out after [0-9.]+ s","s":\{"[a-zA-Z]+":[0-9]+\.[0-9]{3}(,"[a-zA-Z]+":[0-9]+\.[0-9]{3})*\}\}$'
snappending() {
  local p x=()
  for p in "$SNAPTIMES".*.pending; do
    [ -f "$p" ] || continue
    { mapfile -t x < "$p"; } 2>/dev/null || x=()
    if [ "${#x[@]}" = 1 ] && [[ ${x[0]} =~ $SNAPPENDRE ]]; then pl+=("${x[0]}"); pend+=("$p")
    else echo "conveyor: $p line $((${#x[@]} > 1 ? 2 : 1)) is not a timed-out build's times line; it is left out" >&2; rm -f -- "$p"; fi
  done
}
# `snapshot --times`: a header, then one row a stage of SNAPTIMES's kept lines, in SNAPSTAGES's order (total last): the
# lines that have it, and its p50, p95 (nearest rank) and max in seconds. A stage no line has gets no row. It builds
# nothing and takes no lock: a line is appended whole. No file, or an empty one, prints that no build has ended. Each
# line must be an object whose s is a non-empty object of SNAPSTAGES's stages, each a number of seconds 0 or more: at
# the first other line it prints nothing but that line's number on stderr, and exits 1.
snaptimesprint() {
  local out k n a b c
  if [ ! -s "$SNAPTIMES" ]; then echo 'no snapshot build has ended since the times were kept'; return 0; fi
  # The rank of p is ceil(n * p / 100), worked in whole numbers.
  out=$(jq -nrR --arg st "$SNAPSTAGES" '
    ($st | split(" ")) as $order
    | def good: (fromjson? // null) | objects | .s | objects
        | select(length > 0 and all(to_entries[]; (.key | IN($order[])) and (.value | type) == "number" and .value >= 0));
    [inputs] as $ls
    | ([range($ls | length) | select([$ls[.] | good] == [])] | first) as $bad
    | if $bad != null then ["bad", $bad + 1] | @tsv
      else [$ls[] | good] as $s
        | $order[] as $k | [$s[][$k] | numbers] | sort | length as $n | select($n > 0)
        | [$k, $n, .[($n * 50 + 99) / 100 | floor - 1], .[($n * 95 + 99) / 100 | floor - 1], .[-1]] | @tsv end' "$SNAPTIMES") \
    || { echo "conveyor: $SNAPTIMES could not be read" >&2; return 1; }
  if [[ $out == bad$'\t'* ]]; then
    echo "conveyor: $SNAPTIMES line ${out#bad$'\t'} is not a build's stage times, {..., \"s\": {<stage>: <seconds>}} of the stages $SNAPSTAGES" >&2
    return 1
  fi
  printf '%-9s %6s %9s %9s %9s\n' stage count p50 p95 max
  while IFS=$'\t' read -r k n a b c; do
    LC_ALL=C printf '%-9s %6d %9.3f %9.3f %9.3f\n' "$k" "$n" "$a" "$b" "$c"
  done <<<"$out"
}
# pylib.snapshot's build (pylib/snapshot/assemble.py) on SNAPARGS (snapfacts(), lib/snapshot.sh): the daemon's (its
# module snapshot) with CONVEYOR_STDB_SOCK set and CONVEYOR_STDB_DIRECT not, as stdb() asks it (lib/records.sh); else,
# and where no daemon listens on the socket (stdbrpc's 69), `python3 -S -m pylib.snapshot` of its own (PYMOD,
# lib/records.sh: run by its __main__, from the engine folder the libraries above are sourced from, never from the
# caller's folder, as the release closure follows a module run by name to its file). The daemon gives a build's stderr
# (its notices too) as the build writes it (request(), pylib/daemon.py), and a stop of the snapshot never reaches the
# daemon's build.
snappy() {
  local rc
  if [ -n "${CONVEYOR_STDB_SOCK:-}" ] && [ -z "${CONVEYOR_STDB_DIRECT:-}" ]; then
    stdbrpc snapshot "$CONVEYOR_STDB_SOCK" 0 "$ST" "${SNAPARGS[@]}" "stages=${CONVEYOR_SNAPSTAGES:+$CONVEYOR_SNAPSTAGES.py}" times=1 < /dev/null; rc=$?
    [ "$rc" = 69 ] || return "$rc"
  fi
  (PYTHONPATH="$HERE" exec python3 -S -c "$PYMOD" pylib.snapshot.__main__ "$ST" "${SNAPARGS[@]}" "stages=${CONVEYOR_SNAPSTAGES:+$CONVEYOR_SNAPSTAGES.py}" times=1 < /dev/null)
}
# The snapshot build: pylib.snapshot's (snappy), on the facts snapfacts() (lib/snapshot.sh) gives it. Each step's time
# goes to its stage (facts, python) of SNAPT; with times=1 the Python build gives its own stages on its snaptimes line,
# and with the fact stages (CONVEYOR_SNAPSTAGES.py, set by the live feed) writes each one to that file as it ends.
snapbuild() {
  local t=${EPOCHREALTIME/[.,]/} rc
  snapfacts; rc=$?; snaptime facts "$t"; [ "$rc" = 0 ] || return "$rc"
  t=${EPOCHREALTIME/[.,]/}; snappy; rc=$?; snaptime python "$t"; return "$rc"
}
snapkeep() {
  local feed=$GITHUB n=$KEPT.$BASHPID rc GITHUB=${GITHUB:-$SNAPGH} a p c=$KEPTREAD.$BASHPID g had=() e ep q w=$KEPTRUNS.$BASHPID
  [ -z "$feed" ] || for a in "$feed"/*; do [[ $a = *.new ]] || [ "$a" = "$feed/issues" ] || [ ! -e "$a" ] || had+=("$a"); done
  for a in "$KEPT".*.asked; do
    p=${a#"$KEPT".}; p=${p%.asked}
    [[ $p =~ ^[0-9]+$ ]] && ! kill -0 "$p" 2>/dev/null && rm -f -- "$a"
  done
  g=$(snapsums)
  # The map file the project keeps itself, as this build reads it (test.map that names one: mapread(),
  # pylib/snapshot/testmap.py), and whether it is there (1 or 0), for snapinputs; none for no such map (off, or the
  # map Conveyor makes, in M already). Kept (KEPTMAP) only with the snapshot this build keeps, as KEPTRUNS is. Bug: a
  # failed build wrote it, so a map removed before that build counted as unchanged against the older kept snapshot.
  local tm='' m=$KEPTMAP.$BASHPID; packget test.map tm 2>/dev/null || tm=''
  case $tm in '' | off) tm='' ;; /*) ;; *) tm=$MAIN/$tm ;; esac
  { printf '%s\n' "$tm"; [ -z "$tm" ] || { [ -e "$tm" ] && echo 1 || echo 0; }; } > "$m" 2>/dev/null || rm -f "$m"
  # Whether the benchmark runs file is there as this build begins, for snapinputs: kept (KEPTRUNS) only with the
  # snapshot this build keeps, so a failed build leaves the kept snapshot's.
  { [ -e "$ST/bench/swe/runs.jsonl" ] && echo 1 || echo 0; } > "$w" 2>/dev/null || rm -f "$w"
  # The build's stderr goes to KEPT.err (one build at a time: the lock), whose first line a failure records
  # (snapfailed), and to the caller's stderr as it is written (tee, waited for before KEPT.err is read). A notice the
  # build gives as it runs (that it is made anew, a set-aside record put back, the history not written) is no error:
  # the bash build gives it on fd SNAPSAY, the caller's stderr; pylib.snapshot gives it on stderr, which snapfailed
  # passes over. Either way the caller sees it before the build ends (#282), and a failure never records it.
  # SNAPQUIET: the caller's stderr is /dev/null, which the build's own (the pipe) cannot show, or the background
  # writer's log (SNAPWRITER, snapwriter), which no caller reads: no note is marked said.
  # The Python build's snaptimes line (snappytimes) goes to KEPT.err alone, not to the caller's stderr.
  q=''; [ ! /dev/fd/2 -ef /dev/null ] && [ -z "${SNAPWRITER:-}" ] || q=1
  exec {e}> >(tee -- "$KEPT.err" | grep --line-buffered -v '^snaptimes ' >&2) && ep=$! || return 1
  { : > "$KEPT.at" && SNAPQUIET=$q SNAPSAY=4 SNAPCOUNTS=$c SNAPNOTES=$KEPT.notes snapbuild > "$n" && [ -s "$n" ] \
    && { [ -z "$feed" ] || snapfed "$feed" "${had[@]}" || { echo "conveyor: the watch feed folder $feed or a file in it was removed during the snapshot build; it was not kept" >&2; false; }; } \
    && p=${EPOCHREALTIME/[.,]/} && touch -r "$KEPT.at" "$n" && mv -f "$n" "$KEPT" && snaptime publish "$p"; } 4>&2 2>&"$e"; rc=$?
  exec {e}>&-; wait "$ep" 2>/dev/null || :
  # A count that could not be taken leaves the last one, now older than the kept snapshot: recordsnow takes none.
  [ "$rc" != 0 ] || printf '%s\n' "$g" > "$KEPT.gh" || :
  if [ "$rc" = 0 ]; then [ ! -e "$c" ] || { mv -f "$c" "$KEPTREAD" && touch "$KEPTREAD"; } 2>/dev/null || :; [ ! -e "$SNAPFAIL" ] || rm -f "$SNAPFAIL"
    mv -f "$w" "$KEPTRUNS" 2>/dev/null || rm -f "$w" "$KEPTRUNS"
    mv -f "$m" "$KEPTMAP" 2>/dev/null || rm -f "$m" "$KEPTMAP"
  else rm -f "$n" "$c" "$w" "$m"; snapfailed "$rc"; fi
  snaptimesadd "$rc"
  return "$rc"
}
# The background writer (libraries sourced): it builds while the kept snapshot is due, then while an input changed,
# asking GitHub before it takes the lock for each build, unless a call asked after the kept snapshot's build began
# (that call's build is still to come) or one is asking now (it builds next: this writer ends). A build begins SNAPGAP
# seconds after the last one began at the soonest (KEPT is dated when that began), whichever writer made it.
snapwriter() {
  local due=snapdue rc SNAPWRITER=1
  while $due; do
    SNAPT=() SNAPT0=${EPOCHREALTIME/[.,]/}
    snapask "$KEPT" nowait || break
    [ -n "$GITHUB" ] || snaptime github "$SNAPT0"
    ( t=${EPOCHREALTIME/[.,]/}; flock -n 9 || exit 3
      snaptime lockWait "$t"
      $due || exit 0
      # Still current (snapsame): KEPT and KEPT.at are dated when the look began (KEPT.checked), not built, so an input
      # that changes after the look is newer than KEPT. KEPTREAD, when it was the kept build's, is dated after them.
      # Exit 4: the writer ends.
      if [ "$due" = snapdue ]; then
        r=; [ ! "$KEPTREAD" -nt "$KEPT" ] || r=1; : > "$KEPT.checked" || exit 1
        ! snapinputs && snapsame && touch -r "$KEPT.checked" "$KEPT.at" "$KEPT" && { [ -z "$r" ] || touch "$KEPTREAD"; exit 4; }
      fi
      s=$(($(p_mtimes "$KEPT" | cut -d' ' -f1) + SNAPGAP - $(date +%s))); [ "$s" -le 0 ] || { t=${EPOCHREALTIME/[.,]/}; sleep "$s"; snaptime gap "$t"; }
      # A `watch` feed folder removed since the writer began (#2214): a build from it reads no GitHub answer (ghReached
      # false), so the writer ends unbuilt; a later call with no feed builds from SNAPGH.
      [ -z "$GITHUB" ] || [ -d "$GITHUB" ] || exit 4
      snapkeep ) 9>>"$KEPT.lock"; rc=$?
    # Another writer holds the lock (it builds again for a change after its own build began), or the build failed.
    [ "$rc" = 0 ] || break
    due=snapinputs
  done
  snaplogkeep
}
# The background writer's stderr (SNAPLOG, beside KEPT): what its builds and GitHub asks say (an adopt that ran out
# of time among them), which no caller reads, as the writer keeps none of the caller's descriptors. Only its last
# SNAPTIMESKEEP lines are kept: cut in place when the writer ends (bash alone, no program a build), and only while it
# holds the build lock and the GitHub ask's lock, taken with no wait: a build or an ask that holds one writes to the log,
# and a line it adds between the read and the rewrite here would be lost (an adopt that ran out of time, say). A lock
# held: nothing is cut; the holder, or a later writer, cuts it as it ends.
SNAPLOG=$KEPT.log
snaplogkeep() {
  local a=() k g
  { exec {k}>>"$KEPT.lock" {g}>>"$SNAPGH.lock"; } 2>/dev/null || return 0
  if flock -n "$k" && flock -n "$g" && { mapfile -t a < "$SNAPLOG"; } 2>/dev/null; then
    [ "${#a[@]}" -le "$SNAPTIMESKEEP" ] || printf '%s\n' "${a[@]: -$SNAPTIMESKEEP}" > "$SNAPLOG" 2>/dev/null || :
  fi
  exec {k}>&- {g}>&-
}
# The kept snapshot as a reader gets it: snapshotAt and snapshotAge (to the millisecond: the stream dates what a
# snapshot read by it, watch.py) first, then recordsNewer, then the snapshot's own fields. recordsNewer is true when
# the card records or the retried file changed after its build began: its belt can leave out a card begun since. A
# retry rewrites the records, so the next build reads them whole and can take minutes (#1032: the Foreman's watcher
# read the snapshot from before the retry, with the belt empty, and woke the Foreman with "Conveyor is idle").
# controlNewer is true when the control record changed after that build began: a release or a hold since can change
# what is picked, so the Foreman's watcher calls no such snapshot idle (#1961: `control release` writes the control
# record alone, and the watcher woke the Foreman with "Conveyor is idle" while the released issue was ready to pick).
# While recordsNewer is true, or loop.json changed after that build began (its counts are newer than the snapshot's),
# recordsNow (recordsnow) follows it, and each card of its started is added to the belt (its issue taken out of
# queue.next, queue.order and queue.waiting, a card with no GitHub issue out of queue.cards, a main-red fix out of
# queue.red, and each of them out of queue.unserved, whose counts then name only what is still queued); a main-red fix
# of the commit of a failed push check (health.pushError.sha) is that block's fix card (pushError.fix), in its step.
# KEPTREAD (snapkeep) is taken only when it is newer than the kept snapshot: an older one is an older build's. A newer
# build that replaces both after this test puts its snapshot in place first, and the snapshot is read here last: its
# counts go with the snapshot printed, and an older snapshotAt only reads lines again (recordsnow lists a card once).
# A card's count can fall from one build to the next (quarantine(), lib/views.sh, sets one line of a card aside and
# keeps its others), so the older counts with the newer snapshotAt can leave out a line of that card that only its
# count would read.
# health.pushFlaky's held as the control record holds now (health() in lib/views.sh): its issues that the record's
# held names. `control release` changes only the control record, so the kept snapshot said a released issue was held
# for the owner until the next build, and the Foreman's wake, keyed by the push's time, kept saying it. Set only when
# the record is newer than the build, or is gone or empty (its defaults: none held), and the kept snapshot has a
# pushFlaky. The record is read only when its held is a list of numbers, as ctlcheck() (lib/control.sh) accepts it
# (no held key: its defaults' none); any other record, or one that cannot be read, leaves the kept held. It is read
# once, into snapprint's ct (jq's $ctl): one replaced or removed while jq starts is not read half. Adds to snapprint's
# jf. One grep more while the record is newer or gone, and one jq after a match.
# The same record's held for open.held: an issue whose reasons give your hold ({kind: "you"}) that the record no
# longer holds loses that reason, and gets released as the record's released dates it (a date, or {at} with one; else
# null), so `foreman status` says "you released it <at>" and names only what still holds it. Bug (#2038): after a
# release, the kept snapshot said "your hold: control release" until the next build, while `control release` said the
# issue was not held, so the owner ran the command that had done its work again and again. An issue left with no
# reason that is not in the pick list (the kept queue.holding names each one there) gets the reason a build gives it
# (reasons(), pylib/snapshot/snapopen.py): {kind: "parent"} for a follow-up, which waits for its parent to land, else
# {kind: "other"}; one in the pick list is picked as the next build shows. An issue held by you alone that no longer
# is moves out of open.split's you to the count its row is in now (heldin, SNAPDEFS), its countIn too when every
# issue has one (countins: open.split is then their tally). Bug: a released follow-up stayed counted as held by you.
snapheld() {
  local cn='' ch
  if [ ! -s "$CONTROL" ]; then cn=1
  elif [ "$CONTROL" -nt "$KEPT" ]; then { ct=$(< "$CONTROL"); } 2>/dev/null && cn=1 || [ -e "$CONTROL" ] || cn=1; fi
  [ -n "$cn" ] || return 0
  ch=' | (if $ctl == "" then [] else ($ctl | fromjson? | objects | if has("held") then .held else [] end | select(type == "array" and all(type == "number"))) end // null) as $ch'
  if LC_ALL=C grep -q '"pushFlaky":{' "$KEPT"; then
    jf+="$ch"' | if $ch == null then . else (.health | objects | .pushFlaky | objects | select(.issues | type == "array")) |= (.held = [.issues[] | select(IN($ch[]))]) end'
  fi
  if LC_ALL=C grep -q '"kind":"you"' "$KEPT"; then
    jf+="$ch"' | (if $ctl == "" then {} else ($ctl | fromjson? | objects | .released | objects) // {} end) as $rel
      | [.queue | objects | .holding | arrays | .[] | objects | .issue | numbers] as $qh
      | if $ch == null then . else (.open | objects) |= ([.held | arrays | .[] | objects | select(owneronly) | .issue] as $y0
        | (.held | arrays | .[] | objects
          | select((.issue | numbers | IN($ch[]) | not) and any(.reasons | arrays | .[]; objects | .kind == "you")))
          |= (.reasons |= map(select((objects | .kind == "you") | not))
            | if .reasons == [] and (.issue | IN($qh[]) | not) then .reasons = [{kind: (if .followup == true then "parent" else "other" end)}] else . end
            | .released = ($rel[.issue | tostring] | if type == "object" then .at else . end | strings // null))
        | [.held | arrays | .[] | objects | select((.issue | IN($y0[])) and (owneronly | not)) | {issue, k: heldin}] as $d
        | if countins then .issues |= map(.issue as $i | ([$d[] | select(.issue == $i) | .k] | first) as $k
            | if $k != null and .countIn == "you" then .countIn = $k else . end) | .split = tally
          elif (.split | type) == "object" then .split |= reduce $d[].k as $k (.;
            .you -= 1 | .[if $k == "landedOpen" and (.landedOpen | type) != "number" then "labelOrRule" else $k end] += 1)
          else . end) end'
  fi
  # The same record's held for control.held, which the Board's All open issues reads as held by you: a release and a
  # pick between the build's copy of the record and its read of the records left the issue there while the belt
  # showed it, and Queue was offered for it. Only the holds the record no longer has go: a hold added since the build
  # stays out until the next build, which reads it with its cause (splitcheck() holds a split umbrella after it writes
  # the split line, which a build that read the cards first lacks, and Queue was offered for the umbrella, which
  # `control release` refuses). Only when the kept snapshot holds an issue (no jq else).
  if LC_ALL=C grep -q '"held":\[[0-9]' "$KEPT"; then
    jf+="$ch"' | if $ch == null then . else (.control | objects | select(.held | type == "array")) |= (.held |= map(select(IN($ch[])))) end'
  fi
  # The same record's now and order lists for control.now and control.order (`control now`, `control order`): a list
  # of issue numbers and card ids, or none (its defaults' empty list); any other shape leaves the kept list. Bug: a
  # `control now` given after the build began was in no `now:` line of `foreman status` until the next build. With
  # the record gone or empty, only a kept list that is not empty can differ, so jq runs only then.
  # A kept control of null (its build could not read the record) is the record over its defaults (control-defaults.json,
  # as ctlread() and recordsnow() read it; the next build checks the rest of it) once the record reads, with now and
  # order as above. Bug: after the record was mended, a `control now` showed in no `now:` line until the next build.
  if [ -n "$ct" ] || LC_ALL=C grep -qE '"(now|order)":\[[^]]|"control":null' "$KEPT"; then
    jf+=' | (if $ctl == "" then {} else ($ctl | fromjson? | objects) // null end) as $cr
      | if $cr == null then . else (if .control == null then .control = ($d[0] * ($cr | del(.now, .order))) else . end)
        | (.control | objects) |= reduce ("now", "order") as $k (.;
          (($cr | if has($k) then .[$k] | select(type == "array" and all(type == "number" or type == "string")) else [] end) // null) as $v
          | if $v == null then . else .[$k] = $v end) end'
  fi
}
# Of the main-red fix cards picked since the build ($z: recordsNow's redPicks, snapprint()), whether ended since or
# not (bug: a fix card picked and blocked before the next build was named nowhere), the one of the commit whose push failed its
# check (health.pushError.sha) is the push block's fix card when the build named none or named that card (the build
# read the main-red record before the pick): pushError.fix is {card, issue, state: its step, name}, needsYou only when
# no loop runs, as health says of a card in progress (FIXHOLDNOW, after it, gives the state health reads). So a wake
# does not miss a fix card the same snapshot shows on the belt (issue 2061).
PUSHFIXNOW=' | (.health | objects | select(.pushError | objects | .kind == "check" and (.fix | type) == "object")) |= (.loop as $lp | .pushError as $e
    | ([$z[] | select(.mainRed == $e.sha and (.card | type) == "string")] | last) as $p
    | if $p != null and ($e.fix.card == null or $e.fix.card == $p.card) then .pushError.fix = ($p | {card, issue, state: .step, name} + {needsYou: ($lp != true)}) else . end)'
# snapprint()'s filter of a kept snapshot when recordsNow names cards with a line since (lines): a card that waited on
# its decision (needsYou.asks) leaves them once any line follows that decision (the answer, the shut, a block or a next
# decision came), so it leaves the Board's Needs you at once, not at the next build; a next question shows from the
# next build, never as the kept one, whose buttons the engine would refuse (decideanswer() --asked, lib/decision.sh).
# A card whose last line since is the decision the kept ask names (recordsNow's asked: its time, the ask's since)
# stays: that line was stamped in the second the build began and is in the kept snapshot, and no line followed it.
ASKSNOW=' | (.needsYou | objects | .asks | arrays) |= map(.card as $c | select(($c | IN($r.lines[]) | not)
    or (($c | type) == "string" and (.since | type) == "string" and (($r.asked | objects | .[$c]) // null) == .since)))'
# snapprint()'s filter of a kept snapshot when recordsNow gives steps: a card of the kept belt with a step line since
# is in the step those lines give (recordsNow's steps), before ANSNOW, so a card that asked since the build has its
# decision row, answered while decide's mark holds. Bug: the kept row's step stayed until the next build: "build" for a
# card that asked and was answered since, and "decision" (waits for your decision) for one that resumed after it. A
# row whose step changes is at it since that step line (stepAt, the Board's "At this step since"); bug: it kept the
# time of the step before. So is a row whose step line since is newer than its stepAt in the same step (a build start
# after an answered decision); bug: it kept the time of the first build start.
STEPSNOW=' | (.belt | arrays) |= map(if type == "object" and (.card | type) == "string" and ($r.steps[.card].step | type) == "string"
      and (.step != $r.steps[.card].step or ((.stepAt | strings) // "") < $r.steps[.card].at)
    then .step = $r.steps[.card].step | .stepAt = $r.steps[.card].at else . end)'
# snapprint()'s filter, after the started cards, of the acts of each belt row whose card has a line since (snapacts()):
# land and fix the build read stay while the card's Test step's start is still its last start or closing line, and
# shut is there when `shut` ends the card now. Bug: the row kept the build's acts, so the Board offered Stop, keep work
# and Start over on a card that began landing since (shut refuses it), and none on a card started since (shut takes it).
# done.step, on a row that has done, is the step its last line began, or file once it filed its slices (snapacts()'s
# begun). Bug: a card that went to wait
# for room under the cap since the build kept done.step land, so Stop now counted it as staying.
ACTSNOW=' | (.belt | arrays) |= map(if type == "object" and (.card | type) == "string" and ($r.acts[.card] | type) == "object"
    then $r.acts[.card] as $a | .acts = ([.acts | arrays | .[] | select($a.test == true and IN("land", "fix"))] + if $a.shut == true then ["shut"] else [] end)
      | (.done | objects) |= (.step = $a.begun) else . end)'
# snapprint()'s filter, after the started cards, of a push block's fix card (health.pushError.fix) with a line since
# (recordsNow's holds): its state is the one health gives (holder(), pylib/snapshot/health.py), and needsYou is true
# when no loop runs or that state asks the owner. A fix card on the kept belt that blocked since was else in its
# build with needsYou false, and a started one had the belt's step (build after its brief line) where health reads
# its last step line (brief).
FIXHOLDNOW=' | (.health | objects | select(.pushError | objects | .kind == "check" and (.fix | objects | .card | type) == "string")) |= (.loop as $lp
    | .pushError.fix.card as $fc | (($r.holds | objects | .[$fc]) // null) as $h
    | if ($h | type) == "object" then .pushError.fix += {state: $h.state, needsYou: ($lp != true or $h.needsYou == true)} else . end)'
# snapprint()'s filter, last, of each read (a kept snapshot's too) while a card's decision has its answer from `decide`
# and its own process has not read it ($am: answeredmarks(), lib/paths.sh): the card leaves needsYou.asks and
# health.asks, as `conveyor.sh health` leaves it, and its decision row on the belt (one recordsNow started, or put in
# its decision step, STEPSNOW, too) gets
# answered true, which `foreman status` shows as "answered, resumes" (watch_jq.py), with answeredAt. Bug (#3041): the ask stayed until
# the next build, or until the card's own process wrote its start line. One program more, only while a mark holds.
# $am is a line a card, "<card><tab><time decide took its answer>" (answeredat()): the row's answeredAt, null when the
# time is not one, so `foreman status` shows how long ago the answer came.
ANSNOW=' | ($am | split("\n") | map(select(. != "") | split("\t"))) as $amt | ($amt | map(.[0])) as $am
    | ((.needsYou | objects | .asks | arrays), (.health | objects | .asks | arrays)) |= map(select(type != "object" or (.card | IN($am[]) | not)))
    | (.belt | arrays) |= map(if type == "object" and .step == "decision" and (.card | IN($am[])) then . + {answered: true,
        answeredAt: (.card as $c | first($amt[] | select(.[0] == $c) | .[1] | strings | select(test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))) // null)} else . end)'
# Each card of answeredmarks() (lib/paths.sh) with its mark's first line, the time decide took its answer
# (decideanswer(), lib/decision.sh), as "<card><tab><time>" a line: ANSNOW's $am.
answeredat() {
  local c k
  for c in $(answeredmarks); do k=''; { IFS= read -r k < "$CARDS/$c.answered"; } 2>/dev/null; printf '%s\t%s\n' "$c" "$k"; done
}
# snapprint()'s filter of a kept snapshot when recordsNow names blocked cards that retry gave back since (gone: no line
# left in the records): each leaves needsYou's waiting and blocked (but for the push item) and the held issues' reasons
# (open.held: its {kind: "card", step: "blocked"}), whether or not a card of its issue started since. Bug (#2699): after
# a retry that left the issue held (a Foreman's `retry --no-decision`) and the owner's release, `foreman status` said
# "card blocked: retry" until the next build, while retry said the issue had no card. An issue that the owner alone holds
# then moves from open.split's labelOrRule to its you, as openpart() (pylib/snapshot/snapopen.py) counts it. Bug: it
# stayed under labelOrRule until the next build. When every issue has its countIn, the issue's countIn moves too and
# open.split is their tally (SNAPDEFS), as the build gives both; bug: countIn stayed labelOrRule, so the Board's
# filters listed it there, and a card started since put the tally back.
GONENOW=' | $r.gone as $gone | (.needsYou | objects | (.waiting, .blocked) | arrays) |= map(select(.push == true or (.card | IN($gone[]) | not)))
  | (.open | objects) |= ([.held | arrays | .[] | objects | select(owneronly) | .issue] as $y0
      | (.held | arrays | .[] | objects | .reasons | arrays) |= map(select((type == "object" and .kind == "card" and .step == "blocked" and (.card | IN($gone[]))) | not))
      | [.held | arrays | .[] | objects | select(owneronly) | .issue | select(IN($y0[]) | not)] as $d
      | if countins then .issues |= map(if (.issue | IN($d[])) and .countIn == "labelOrRule" then .countIn = "you" else . end) | .split = tally
        elif (.split | type) == "object" then .split |= (.you += ($d | length) | .labelOrRule -= ($d | length)) else . end)'
# health.loop as loop.json (SAYS) says now, as recordsNow is: true while the process it names runs and started when
# it says (p_alive), else false. A loop that starts writes loop.json, and one that ends changes no file, so the kept
# snapshot can say either wrong until the next build, and the stream built one with --fresh for each (watch.py).
# Only the shape the loop writes is read (saysloop(), lib/paths.sh): with no loop.json, or any other shape, the kept
# health.loop stands. The kept value is set only when it can differ: loop.json
# is newer than the build (a loop started since), or no loop runs and the kept snapshot says true somewhere (one
# grep: an idle machine's reads run no jq for it). A loop that ran at the build and still runs is the build's true.
# Programs more, only while loop.json has that shape: p_alive's ps (two while the process lives), and that grep.
# health.commit goes with it, as the build gives it (healthrun.py): the commit loop.json names while its loop runs
# (only a commit's hex digits; else null), null with none. A loop that restarts on new code writes loop.json with the
# new commit (turnrestart(), lib/run.sh), and the old health.commit stayed until the next build. Adds to snapprint's jf.
snaploopnow() {
  local lv='' lj cm=null
  saysloop; case $? in 0) lv=true ;; 1) lv=false ;; esac
  if [ -n "$lv" ] && { [ "$SAYS" -nt "$KEPT" ] || { [ "$lv" = false ] && LC_ALL=C grep -q '"loop":true' "$KEPT"; }; }; then
    [ "$lv" = false ] || { { lj=$(< "$SAYS"); } 2>/dev/null && [[ $lj =~ ,\"commit\":\"([0-9a-f]{7,64})\"[,}] ]] && cm="\"${BASH_REMATCH[1]}\""; }
    jf+=" | (.health | objects) |= (.loop = $lv | .commit = $cm)"
  fi
}
# The jq defs of snapprint()'s filters, before its program: owneronly, a held row (open.held) whose one kind of reason
# is your hold, which openpart()'s heldcount() (pylib/snapshot/snapopen.py) counts as held by you; countins, open's
# issues each have their countIn (the Board's count filters) and open.split is there; tally, open.split as the tally
# of those countIn, as openpart() gives it; heldin, the count of a held row not held by you alone, as openpart() and
# heldcount() give it (landedOpen, landed, else labelOrRule), and queued for a row left with no reason (in the pick list).
SNAPDEFS='def owneronly: [.reasons | arrays | .[] | objects | .kind] | unique == ["you"];
  def heldin: if .reasons == [] then "queued" elif .landedOpen != null then "landedOpen"
    elif any(.reasons | arrays | .[]; objects | .notPushed == true) then "landed" else "labelOrRule" end;
  def countins: (.split | type) == "object" and (.issues | type) == "array" and all(.issues[]; (.countIn | type) == "string");
  def tally: reduce .issues[].countIn as $k ({queued: 0, you: 0, labelOrRule: 0, landed: 0, landedOpen: 0, belt: 0}; .[$k] += 1);
'
# Sets snapprint()'s sf to `"snapshotFailed":{since, error},`: the failed build since the kept snapshot (SNAPFAIL,
# snapfailed), only in the one shape snapfailed writes; none for a record older than KEPT (a build kept since, or KEPT
# dated again as still current). Any other line is left out, and said on stderr with its file and line.
snapfailjson() {
  [ "$SNAPFAIL" -nt "$KEPT" ] && { sf=$(< "$SNAPFAIL"); } 2>/dev/null || { sf=''; return 0; }
  if [[ $sf =~ ^\{\"since\":(null|\"[0-9TZ:-]+\"),\"error\":\"([^\"\\]|\\.)*\"\}$ ]]; then sf="\"snapshotFailed\":$sf,"
  else echo "conveyor: $SNAPFAIL line 1 is not {\"since\", \"error\"} as a failed snapshot build writes it; snapshotFailed is left out" >&2; sf=''; fi
}
# snapprint()'s kb: who opened the issue of a card the records add (by and from: a started card, a blocked one with a
# note), as the kept snapshot has it: the card's own row of the belt, else its open issue's (open.issues), else, for a
# card of no GitHub issue, the waiting card its entry was (queue.cards). The records do not have them.
KEPTBY=' | ([.belt | arrays | .[] | objects | select(.card | strings) | {key: .card, value: ({by, from} | with_entries(select(.value != null)))}] | from_entries) as $kbc
      | ([.open | objects | .issues | arrays | .[] | objects | select(.issue | numbers) | {key: (.issue | tostring), value: ({by, from} | with_entries(select(.value != null)))}] | from_entries) as $kbi
      | ([.queue | objects | .cards | arrays | .[] | objects | select(.from | strings) | {from} as $f | (.pins // [.card])[] | strings | {key: ., value: $f}] | from_entries) as $kbe
      | def bykept: $kbc[.card | strings] // (if (.issue // 0) == 0 then [(.entry, .card) | strings | $kbe[.] // empty] | first // {} else $kbi[.issue | tostring] // {} end); .'
# snapprint()'s Foreman notes filter: attaches notes to kept needsYou.blocked while still blocked, appends newly blocked
# noted cards from recordsNow.blocked to needsYou.blocked (fromRecords: true), and removes those added cards from .belt
# so /units and the Board never draw one card as both running and blocked.
NOTESNOW=' (if ($r | type) == "object" and ($r.blocked | type) == "array" then [$r.blocked[].card] else null end) as $held
      | (.needsYou | objects | .blocked | arrays) |= noted($held)
      | if $held != null and (.needsYou | type) == "object" and (.needsYou.blocked | type) == "array"
        then [.needsYou.blocked[].card] as $kb | [$r.blocked[] | select(.foreman != null and (.card | IN($kb[]) | not)) | . + bykept + {fromRecords: true}] as $add
          | .needsYou.blocked += $add
          | if $add != [] then ([$add[].card | strings]) as $ac | (.belt | arrays) |= map(select((.card | IN($ac[])) | not)) else . end
        else . end'
# recordsNow (<r>, recordsnow()) with acts: of each card with a line since (its lines), read from all its lines in the
# records, {shut, test, begun}, read by the build's own rules (keptacts(), pylib/snapshot/acts.py). shut: `shut` ends
# it now, as shutopen() decides (lib/run.sh, stuckstep() and shutends()). test: its last start or closing line is its
# Test step's start (testbegun(), skiprun()'s records part). begun: the step its last line began, or file once it
# filed its slices (begun(), pylib/snapshot/snapbelt.py). ACTSNOW sets them on the card's belt row.
# Fails, printing nothing, when there are none to read.
snapacts() { # <r>
  local ids
  ids=$(jq -r '.lines | arrays | .[] | strings | "{\"card\":\"\(.)\","' <<<"$1" 2>/dev/null) && [ -n "$ids" ] || return 1
  local a
  a=$(LC_ALL=C grep -F -- "$ids" "$STATE" | PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.snapshot.acts) && [ -n "$a" ] || return 1
  jq -c --slurpfile a <(printf '%s' "$a") '. + {acts: $a[0]}' <<<"$1"
}
snapprint() {
  local k s m now newer=false ctl=false at rn='' r='' off=''
  [ "$KEPTREAD" -nt "$KEPT" ] && off=$KEPTREAD
  k=$(p_filekey "$KEPT") && k=${k#* } && [[ $k =~ ^([0-9]+)[.,]([0-9]{3}) ]] || { echo "conveyor: cannot read $KEPT" >&2; return 1; }
  s=${BASH_REMATCH[1]} m=$((BASH_REMATCH[1] * 1000 + 10#${BASH_REMATCH[2]}))
  at=$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$s")
  # The shell's own test of the times (to the nanosecond, as find -newer): no program on each read.
  { [ "$STATE" -nt "$KEPT" ] || [ "$RETRIED" -nt "$KEPT" ]; } && newer=true; [ ! "$CONTROL" -nt "$KEPT" ] || ctl=true
  # The Foreman's notes on blocked cards (NOTES, commands/foreman-note.sh) are read at each print, not by the build:
  # they end when the Foreman's watcher stops renewing them (its session gone), which changes no input of the build.
  # While renewed at most NOTELEASE seconds ago, a blocked card with a note gets it as foreman {note, ask, since}: one
  # of recordsNow's blocked (a card blocked after the build began, which then joins needsYou.blocked too) and one of
  # the kept needsYou.blocked (below), but not the push item, and only when the card was blocked before the note was
  # written (a card blocked again since has a note of an earlier block). One program more, only while there are notes.
  # The notes go to jq as a file ($fn, na; nf only while renewed): as an argument, a long line is too long for one.
  local ns='' nt='' nj='' na='' nf='' rr
  { { read -r ns nt; IFS= read -r nj; } < "$NOTES"; } 2>/dev/null && [ -n "$ns" ] && [[ $nt =~ ^[0-9]+$ ]] \
    && na='(($fn | try fromjson catch null | objects) // {}) as $fn | ' && [ $((EPOCHSECONDS - nt)) -le "$NOTELEASE" ] \
    && nf='def noted($held): map(if .push != true and (.card | type) == "string" and ($fn[.card] | type) == "object"
          and ($held == null or (.card | IN($held[]))) and (($fn[.card].since | strings) // "") >= ((.since | strings) // "")
        then . + {foreman: ($fn[.card] | {note: ((.note | strings) // ""), ask: (.ask == true), since: ((.since | strings) // null)})} else . end);'
  # recordsReadAt (epoch seconds, to the millisecond) is the clock just before recordsNow's read, never after it: the
  # Stop hook dates the read by it (keptblocked(), pylib/foreman/common.py). snapshotAt + snapshotAge cannot, as
  # snapshotAt is cut to the second and snapshotAge counts from the kept file's time to the millisecond.
  if [ "$newer" = true ] || [ "$SAYS" -nt "$KEPT" ]; then
    local ra; ra=${EPOCHREALTIME/[.,]/}; ra=$((10#$ra / 1000))
    r=$(recordsnow "$at" "$off" 2>/dev/null) && [ -n "$r" ] || r=null
    [[ $r != *'"lines":["'* ]] || ! rr=$(snapacts "$r") || [ -z "$rr" ] || r=$rr
    [ -z "$nf" ] || [[ $r != '{'* ]] || ! rr=$(jq -c --rawfile fn <(printf '%s' "$nj") "$na$nf"' if (.blocked | type) == "array" then .blocked |= noted(null) else . end' <<<"$r") || r=$rr
    printf -v rn '"recordsNow":%s,"recordsReadAt":%d.%03d,' "$r" $((ra / 1000)) $((ra % 1000))
  fi
  local sf; now=${EPOCHREALTIME/[.,]/}; now=$((10#$now / 1000)); m=$((now > m ? now - m : 0)); snapfailjson
  printf '{"snapshotAt":"%s","snapshotAge":%d.%03d,"recordsNewer":%s,"controlNewer":%s,%s%s' "$at" $((m / 1000)) $((m % 1000)) "$newer" "$ctl" "$sf" "$rn"
  # A card started since joins the belt (recordsNow's started) and its issue leaves the queue's lists, so it is not
  # shown in Queue and on the belt at once. One with no GitHub issue leaves the waiting cards (queue.cards: the entry
  # its picked line names, or its id among an entry's pins) and the main-red fix cards (queue.red: the commit its
  # picked line names), so the Rules tab's lanes do not give it a second lane. Neither goes by title: a fix's title
  # grows with the cases that fail on its commit before the pick, and two entries can share one. Its issue leaves the held issues
  # (open.held); held or queued, its countIn (open.issues: the Board's count filters) is belt and open.split the tally of countIn (with no countIn, the count
  # of the split it was held in goes to the belt's), as a build lists no issue on the belt as held or queued. A main-red fix of a failed push check is its fix card (PUSHFIXNOW).
  # A card of its issue in Needs you (needsYou waiting and blocked, but for the push item, which names a landing not
  # pushed) leaves it when the records now hold it neither blocked nor waiting (recordsNow): retry took its lines out.
  # One the records still hold stays: a land-branch card can start beside a blocked card of its issue (pickbranch(),
  # lib/lane.sh). #1633: a retried issue building read "card blocked: retry" in the Foreman's status and stayed in
  # Needs you until the next build. Of the kept priceNotes and repeatNotes, only those whose line the plugin-bugs.md
  # they were read from (KEPT.notes) still holds are given when it changed after the build began: stop.sh can have
  # marked one filed (its line rewritten), or the Board's File or Dismiss taken it out, and a Board on another machine
  # would add it to its own notes again; the notes still open stay, so a new Board there gets them. The next build gives
  # them as the file holds them then. With no KEPT.notes (a kept snapshot an older engine built, or one whose file
  # could not be written), what they were read from is not known, so both are left out: no [] that a Board on another
  # machine with no priceFiled reads as each note gone (dashboard.sh foremen()). One program more, only while one holds.
  local jf='.' pf=''
  local kb=$KEPTBY # who opened the issue of a card the records add
  local pb=''
  if { read -r pf < "$KEPT.notes"; } 2>/dev/null; then
    [ -z "$pf" ] || [ ! "$pf" -nt "$KEPT" ] || { { pb=$(< "$pf"); } 2>/dev/null
      jf='($pb | split("\n")) as $pl | ((.priceNotes, .repeatNotes) | arrays) |= map(select(IN($pl[])))'; }
  else jf='del(.priceNotes, .repeatNotes)'; fi
  snaploopnow
  local ct='' am; snapheld; am=$(answeredat)
  # The Foreman's notes on blocked cards (NOTES, commands/foreman-note.sh), from nf above: a card of the kept
  # needsYou.blocked gets its note while the records still hold it blocked (recordsNow's blocked, when the records are
  # newer than the build: a retry took its lines out). A card of recordsNow's blocked with a note (blocked after the
  # build began) joins needsYou.blocked, fromRecords true as on the Board: /units and the Board's Needs you column read
  # only needsYou, so its note would else show nowhere but in Overview until the next build. foremanNoteAt: the newest note's since (null with none), which a retry leaves, and the lease's end (na): a Board that read no snapshot until then gets it too. The Board keeps it (foreman_notes).
  [ -z "$nf" ] || jf+="$kb | $nf$NOTESNOW"
  [ -z "$na" ] || jf+=' | .foremanNoteAt = ([$fn[] | objects | .since | strings | select(test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$"))] | max)'
  [[ $r != *'"lines":["'* ]] || jf+=$ASKSNOW; [[ $r != *'"steps":{"'* ]] || jf+=$STEPSNOW; [[ $r != *'"gone":["'* ]] || jf+=$GONENOW; [[ $r != *'"started":[{'* ]] || jf+="$kb"' | [$r.started[].issue | numbers | select(. > 0)] as $n
      | [(.queue | objects | (.next, .order, .holding, .waiting)), (.open | objects | .held) | arrays | .[] | objects | select(.followup == true) | .issue | numbers] as $kfu | .belt =(.belt // []) + ($r.started | map(. + bykept + {followup: (.cardKind == "followup" or ((.issue // 0) > 0 and (.issue | IN($kfu[]))))} | del(.mainRed, .entry)))
      | (.queue | objects | (.next, .order, .waiting) | arrays) |= map(select((.issue | IN($n[])) | not))
      | [$r.started[] | select((.issue // 0) == 0)] as $z | [$z[] | (.entry, .card) | strings] as $zc | [$z[].mainRed | strings] as $zs
      | (.queue | objects | .cards | arrays) |= map(select(any((.pins // [.card])[]; IN($zc[])) | not))
      | (.queue | objects | .red | arrays) |= map(select(.sha | IN($zs[]) | not))
      | (.queue | objects | select(.unserved | type == "array")) |= ([(.order | arrays | .[] | objects | .issue), (.cards | arrays | .[] | objects | .card), (.red | arrays | .[] | objects | .sha)] as $left
          | .unserved |= map(.cards |= map(select(IN($left[]))) | .count = (.cards | length) | select(.count > 0)))
      | (.open | objects | select(.held | type == "array")) |= ([.held[] | select(.issue | IN($n[]))] as $g
          | .held -= $g
          | if countins then .issues |= map(if (.issue | IN($n[])) then .countIn = "belt" else . end) | .split = tally
            elif (.split | type) == "object" then ($g | map(select(owneronly)) | length) as $you | ($g | map(select(any(.reasons[]; .notPushed == true))) | length) as $np | ($g | map(select(.landedOpen != null)) | length) as $lo
              | .split |= (.you -= $you | .landed -= $np | .labelOrRule -= (($g | length) - $you - $np - $lo)
                | if (.landedOpen | type) == "number" then .landedOpen -= $lo else .labelOrRule -= $lo end | .belt += ($g | length)) else . end)
      | ([$r.blocked, $r.waiting | arrays | .[].card | strings]) as $now
      | (.needsYou | objects | (.waiting, .blocked) | arrays) |= map(select(.push == true or (.issue | IN($n[]) | not) or (.card | IN($now[]))))'
  [[ $r != *'"redPicks":[{'* ]] || jf+=' | $r.redPicks as $z'"$PUSHFIXNOW"
  [[ $r != *'"holds":{"'* ]] || jf+=$FIXHOLDNOW; [ -z "$am" ] || jf+=$ANSNOW; [[ $r != *'"acts":{"'* ]] || jf+=$ACTSNOW
  # Release and Shut change the waiting cards before the next build replaces the Board's snapshot.
  local heldargs=()
  if [ "$TESTACTS/cards.json" -nt "$KEPT" ]; then
    heldargs=(--slurpfile tc "$TESTACTS/cards.json")
    jf+=' | (INDEX($tc[0].cards[] | select(.held == true); .id)) as $heldcards
      | (.needsYou | objects | .heldCards | arrays) |= map(select($heldcards[.card]))'
  fi
  # recordsNow and the filter go by file (-f) too: either can be more than one argument may be (Linux: 128 KiB). Both are written by printf, a builtin (#2609).
  triage "$SNAPDEFS"'$rs[0] as $r | '"$na$jf" "${heldargs[@]}" --slurpfile rs <(printf '%s' "${r:-null}") --rawfile fn <(printf '%s' "$nj") --rawfile am <(printf '%s' "$am") --rawfile ctl <(printf '%s' "$ct") --slurpfile d "$HERE/lib/control-defaults.json" --rawfile pb <(printf '%s' "$pb") "$KEPT" | tail -c +2
}
# Split-part place {n, of[, grown]} for recordsnow(): from kept needsYou.blocked, belt and queue.cards (by card id
# and pins), plus split lines since the snapshot (never grown cuts), matched by card id or picked.entry.
RECPARTS='([$s.needsYou | objects | .blocked | arrays | .[] | objects | select((.card | type) == "string" and (.part | type) == "object") | {key: .card, value: .part}]
  + [$s.belt | arrays | .[] | objects | select((.card | type) == "string" and (.part | type) == "object") | {key: .card, value: .part}]
  + [$s.queue | objects | .cards | arrays | .[] | objects | select(.part | type == "object") | .part as $p | ([.card] + (.pins | arrays // [])) | unique[] | strings | {key: ., value: $p}]
  + [$new[] | select(.step == "split" and (.split.cards | arrays | length > 0)) | .split.cards as $sc | range($sc | length) as $i | select($sc[$i] | type == "string") | {key: $sc[$i], value: {n: ($i + 1), of: ($sc | length)}}]
  | from_entries) as $parts
  | ([$new[] | select(.step == "picked" and (.card | type) == "string" and (.entry | type) == "string") | {key: .card, value: .entry}] | from_entries) as $ents
  | def recpart: ($parts[.card] // ($ents[.card] as $e | if $e then $parts[$e] else null end)) as $p | if $p != null then {part: $p} else {} end; '
# What the card records and loop.json say now, which stay current while a new build takes minutes: the kept snapshot
# can show nothing blocked and nothing building while cards block and build (#1101). One object: blocked, each card
# the records hold blocked now, as {card, issue, name, title, reason, since, waitsOn[, part]} (title: the belt's, else
# its picked line's; waitsOn: the sibling card a split part is blocked on, as needsYou.blocked has it, else null; part:
# a split part's place {n, of[, grown]} from RECPARTS, when known): the kept snapshot's health blocked and waiting,
# but for a card with a closing line since <snapshotAt> or with no line left (retried), and each card whose last
# closing line (landed, closed, blocked or pushed) since then is blocked (a pushed line does not follow a blocked line
# of a failed filing, rows.jq filingfail: that blocked line, read before the pushed one when it came before
# <snapshotAt>, stays the closing line); of those, a card stopped for the owner's yes
# (its reason starts with YES or LINTYES, yesforms() with the pack's owner.name: block(), lib/card.sh) is in waiting
# instead, as views.sh splits health's, with its sentence: the reason after that start; building, waitingCount and
# running, the running loop's count at its last turn (loop.json, run(): running is every card of it in progress, in
# review and in its Test step too), building and running each with each card in progress (on the kept belt and not
# landed, or in started) that loop.json's cards do not name, picked at or after loop.json's last write (turncount()
# writes it before the turn's pick, and again only when it changes, so a read between two picks of one turn has the
# card on the belt but not in the count), building not with one loop.json's others names (a `land-branch` card the
# loop counted in building already, cardsother(); bug: one picked in the second of that write counted twice, 2/4 slots
# for one card), null when no process of that loop lives, and left out when there is no
# loop.json (the loop does not run on this machine, so there is no count of it here to read); landed, the
# count of landed cards on the belt for their push, which no loop count holds: those the kept snapshot's belt has
# landed with no closing line since, and, unless the rule "Push when a card lands" is off, each card whose last
# closing line since is landed (a card pushed since leaves it, though the belt keeps it until its issue closes), but
# for one loop.json's cards still name, in either list: running counts it until the loop's next turn; started,
# each card picked since that the kept belt does not hold, with no closing line since and still in the records, as a
# belt card {card, issue, name, title, step (from its last step line, as rows.jq names it, roughly), stepAt, landed
# false, fromRecords true: it is in no full build yet, so it has no track, model or cost; lane and cardKind: those its
# picked line names, else null (lib/cardlanes.sh), so the Board's belt shows its lane at once (as it joins the kept
# belt, snapprint() adds followup, as a build gives it: true when its kind is followup or the kept queue's next, order,
# holding or waiting, or the kept open.held (an issue a rule skipped), lists its issue as a follow-up, so the Board's
# follow-up counts keep a card that moves from Queue to the belt); mainRed and entry: the
# main commit (redpick()) and the Tests page entry (testpick()) its picked line names, else null}; redPicks, each
# main-red fix card picked since that the kept belt does not hold and the records still hold, ended since or not, as
# {card, issue, name, step, mainRed} (PUSHFIXNOW); steps, {card: {step,
# at}} of each card the kept belt holds with a step line since and no closing line since: its step as started gives it,
# and at, the time of that step line (STEPSNOW); lines, each card with a line
# since (one the kept snapshot names stuck has moved on: the Foreman's watcher, recheck(); one of the kept
# needsYou.asks no longer waits on the question kept: ASKSNOW leaves it out); asked, each card whose last line since
# is a decision line, with that line's time (ASKSNOW keeps the ask of that time); holds, each card of no GitHub issue
# with a line since, as {state, needsYou}: its state as health's holder() reads it, and needsYou when that state asks
# the owner whether or not a loop runs (FIXHOLDNOW); gone, each card the kept snapshot holds
# blocked (health's blocked and waiting, needsYou's, and the held issues' card reasons) with no line left in the records:
# retry gave it back (GONENOW leaves it out; the archive moves no blocked card). Nothing is
# printed when the pack names no owner. A line since is one stamped at <snapshotAt> or later, or a card's line past
# that card's count in <counts> (KEPTREAD, snapkeep): a line stamped before the build began that waited for the
# records' lock is appended after the build copied them. A line the snapshot may hold (of the second the build began,
# or appended before its copy) is read again: a card is listed once. Counts that cannot be read are taken as none
# given: only the times count. The rule "Push when a card lands" is the control record's now (as ctlread() reads it,
# lib/control.sh: its defaults under it, null when it does not read), not the kept snapshot's: a card that lands after
# the owner turned the rule on is counted.
# Only the lines since are read whole: a line's first "time" field is its own (line(), lib/records.sh).
recordsnow() { # <snapshotAt> [<counts>]
  local p at b=null YES LINTYES o c=/dev/null here=true
  [ ! -s "$CONTROL" ] || c=$CONTROL
  [ -e "$SAYS" ] || here=false
  o=$(jq -er '.owner.name | strings' "$MAIN/.conveyor/project.json" 2>/dev/null) || return 1
  yesforms "$o"
  p=$(jq -r '.pid | numbers' "$SAYS" 2>/dev/null) && [ -n "$p" ] && kill -0 "$p" 2>/dev/null && at=$(p_stat "$SAYS") \
    && b=$(jq -c --argjson at "${at#* }" '{building: (.building | numbers), waiting: (.waiting | numbers), running: (.running | numbers), cards: [.cards | arrays | .[] | strings], others: [.others | arrays | .[] | strings], at: $at}' "$SAYS" 2>/dev/null) \
    && [ -n "$b" ] || b=null
  # lb: each card's last blocked line not read, while no landed or closed line follows it: it is read just before a
  # pushed line since, as the closing line that pushed line leaves in place when its filing failed (rows.jq filingfail).
  LC_ALL=C awk -v t="\"time\":\"$1\"" -v f="${2:-}" 'BEGIN { if (f != "") { while ((r = (getline l < f)) > 0) { j = index(l, "\t"); k[substr(l, j + 1)] = substr(l, 1, j - 1) + 0 }; if (r < 0) f = "" } }
    { c = ""; e = ""; if (match($0, /^\{"card":"[^"]*"/)) { c = substr($0, 10, RLENGTH - 10); if (f != "") s[c]++ }
      if (c != "" && match($0, /^\{"card":"[^"]*","issue":[^,]*,"step":"[a-z]*"/)) { e = substr($0, RSTART, RLENGTH - 1); sub(/.*"/, "", e) }
      i = index($0, "\"time\":\""); p = (c != "" && f != "" && s[c] > k[c]) || (i && substr($0, i, length(t)) >= t)
      if (p && e == "pushed" && lb[c] != "") { print lb[c]; lb[c] = "" }
      if (e == "blocked") lb[c] = p ? "" : $0; else if (e == "landed" || e == "closed") lb[c] = ""
      if (p) print }' "$STATE" \
    | jq -cnR --slurpfile k "$KEPT" --argjson loop "$b" --argjson here "$here" --arg yes "$YES" --arg lintyes "$LINTYES" --arg priv "$PRIVSHUT" --rawfile ids <(LC_ALL=C grep -o '^{"card":"[^"]*"' "$STATE") \
      --rawfile ctl "$c" --slurpfile d "$HERE/lib/control-defaults.json" "$(sed -n '/^def filingfail:/,/;$/p' "$HERE/jq/rows.jq")"'
      ($ids | split("\n") | map(select(. != "") | .[9:-1]) | INDEX(.)) as $have
      | [inputs | fromjson? | objects | select((.card | type) == "string" and (.time | type) == "string")] as $new
      | $k[0] as $s
      | ([if $ctl == "" then $d[0] else ($ctl | fromjson? | objects | $d[0] * .) end | .rules | objects | .push] | first) as $push
      # A main-red fix card, a Tests page card or a land-branch card of a branch that names no issue has no issue: its
      # name, as the belt has it, or as its picked line gives it (health() in views.sh), else as the blocked or waiting
      # row of the kept health has it: a card blocked on its filing is off the belt and was picked before the build, so a pushed
      # line since, which leaves its blocked line the closing one, drops that row (bug: its name was then null).
      | ([$s.health | objects | (.blocked, .waiting) | arrays | .[] | objects | select((.card | type) == "string" and (.name | type) == "string") | {key: .card, value: .name}]
         + [$s.belt | arrays | .[] | objects | select((.card | type) == "string" and (.name | type) == "string") | {key: .card, value: .name}]
         + [$new[] | select(.step == "picked") | if (.mainRed | type) == "string" then {key: .card, value: "Main is red (\(.mainRed[0:12]))"}
             elif (.testFile | type) == "string" then {key: .card, value: "Tests page: \(.testFile)"} elif (.noIssue | type) == "string" then {key: .card, value: .noIssue}
             elif .issue == 0 and (.branch | type) == "string" then {key: .card, value: "Branch: \(.branch)"} else empty end] | from_entries) as $names
      # Its title, as the belt has it, or as its picked line gives it: a card picked since has no line on the belt.
      | ([$s.belt | arrays | .[] | objects | select((.card | type) == "string" and (.title | type) == "string") | {key: .card, value: .title}]
         + [$new[] | select(.step == "picked" and (.title | type) == "string") | {key: .card, value: .title}] | from_entries) as $titles
      # A pushed line does not follow a blocked line of a failed filing (rows.jq filingfail): the card stays blocked.
      | ($new | map(select(.step | IN("landed", "closed", "blocked", "pushed"))) | group_by(.card)
          | map(reduce .[] as $x (null; if $x.step == "pushed" and . != null and (. | filingfail) then . else $x end))) as $ends
      | ($ends | INDEX(.card)) as $ended
      # The sibling a split part is blocked on (waitsOn, as needsYou.blocked has it): Retry of the part retries that
      # sibling, so the Board offers no Retry fresh on it (panels/needs.js). Its blocked line names it (partshut(),
      # lib/partwait.sh); a card blocked before the build has it from the kept needsYou.blocked.
      | ([$s.needsYou | objects | .blocked | arrays | .[] | objects | select((.card | type) == "string" and (.waitsOn | type) == "string")
          | {key: .card, value: .waitsOn}] | from_entries) as $won
      | '"$RECPARTS"'([$s.health | objects | (.blocked, .waiting) | arrays | .[] | objects | select((.card | type) == "string")
            | select($have[.card] != null and $ended[.card] == null) | ({card, issue, name: (.name // $names[.card]), title: $titles[.card], reason, since, waitsOn: $won[.card]} + recpart)]
          + [$ends[] | select(.step == "blocked") | ({card, issue, name: $names[.card], title: $titles[.card], reason, since: .time, waitsOn: ((.waitsOn | strings) // null)} + recpart)]) as $all
      | ([$s.belt | arrays | .[] | objects | .card | strings] | INDEX(.)) as $onbelt
      # Of the lines since of one card, its last step line (stepline, null with none) and the step that line $l puts it in,
      # as rows.jq names it, roughly (stepof; null with none).
      # A decision line: the card waits for the answer of the owner (lib/decision.sh); the build start line after the answer puts it in its build again.
      # A pass before the first review (before: "review", pretest(), lib/cardland.sh) goes on to that review, not to the landing.
      # A run held for a machine fault (test held, cardfailed(), lib/cardland.sh) waits in its Test step for the repair
      # or another run, as a build reads its live step (bug: the kept row went from tests to landing).
      | def stepline: map(select((.step | IN("brief", "build", "decision", "fix", "rebase", "review", "test")) or (.step == "start" and .of == "build"))) | last;
        def stepof($l): if $l == null then null elif $l.step | IN("brief", "start") then "build" elif $l.step == "decision" then "decision" elif $l.step | IN("build", "fix", "rebase") then "review"
            elif $l.step == "test" then (if $l.result == "fail" then "fix" elif $l.result == "held" then "tests" elif $l.before == "review" then "review" else "landing" end)
            elif $l.result == "GO" then "tests" elif $l.result == "NO-GO" then "fix" else "review" end;
        def yes: (.reason | type) == "string" and (.reason | startswith($yes) or startswith($lintyes));
        # Not blocked: a card blocked to be shut at once for a privacy hit (PRIVSHUT, privshut(), lib/cardland.sh), as
        # health() leaves it out (lib/views.sh): the Foreman reads this list in place of health.blocked (pylib/foreman/common_wake.py).
        def privshut: $priv != "" and ((.reason | strings | startswith($priv)) // false);
        {blocked: [$all[] | select((yes or privshut) | not)], waiting: [$all[] | select(yes) | . + {sentence: (.reason | if startswith($lintyes) then ltrimstr($lintyes) else ltrimstr($yes) end)}],
         building: $loop.building, waitingCount: $loop.waiting, running: $loop.running,
         landed: ([$s.belt | arrays | .[] | objects | select(.landed == true and (.card | type) == "string" and $have[.card] != null and $ended[.card] == null) | .card]
           + (if $push == false then [] else [$ends[] | select(.step == "landed") | .card] end)
           | map(select(IN($loop.cards // [] | .[]) | not)) | unique | length),
         started: [$new | group_by(.card)[] | select(any(.step == "picked") and $have[.[0].card] != null and $onbelt[.[0].card] == null and $ended[.[0].card] == null)
             | (map(select(.step == "picked")) | last) as $p
             | {card: .[0].card, issue: $p.issue, name: $names[.[0].card], title: $titles[.[0].card], lane: ($p.lane // null), cardKind: ($p.cardKind // null),
                mainRed: ($p.mainRed // null), entry: ($p.entry // null), step: (stepof(stepline) // "brief"), stepAt: last.time, landed: false, fromRecords: true}],
         redPicks: [$new | group_by(.card)[] | select(any(.step == "picked") and $have[.[0].card] != null and $onbelt[.[0].card] == null)
             | (map(select(.step == "picked")) | last) as $p | select(($p.mainRed | type) == "string")
             | {card: .[0].card, issue: $p.issue, name: $names[.[0].card], step: (stepof(stepline) // "brief"), mainRed: $p.mainRed}],
         steps: ([$new | group_by(.card)[] | select($onbelt[.[0].card] != null and $ended[.[0].card] == null) | stepline as $l | select($l != null)
           | {key: .[0].card, value: {step: stepof($l), at: $l.time}}] | from_entries),
         lines: ([$new[].card] | unique),
         asked: ([$new | group_by(.card)[] | last | select(.step == "decision") | {key: .card, value: .time}] | from_entries),
         # holder() of health (pylib/snapshot/health.py), of the lines since: the closing line (a pushed one is of a
         # landed card), else the last line but a push and the lines rowsview.NOTL leaves out (a start line: its step).
         holds: ([$new | group_by(.card)[] | select((.[0].issue // 0) == 0) | .[0].card as $h
           | (if $ended[$h] != null then ($ended[$h].step | if . == "pushed" then "landed" else . end)
              else map(select(.step | IN("push", "landed", "closed", "blocked", "judge", "warm", "land", "fit", "loopend", "hiddenauthor") | not)) | last
                | if . == null then null elif .step == "start" then (.of | strings) // null else .step end end) as $st
           | select($st != null) | {key: $h, value: {state: $st, needsYou: (($st | IN("blocked", "closed")) or ($st == "landed" and $push == false))}}] | from_entries),
         gone: ([$s.health | objects | (.blocked, .waiting) | arrays | .[] | objects | .card | strings]
           + [$s.needsYou | objects | (.blocked, .waiting) | arrays | .[] | objects | select(.push != true) | .card | strings]
           + [$s.open | objects | .held | arrays | .[] | objects | .reasons | arrays | .[] | objects | select(.kind == "card" and .step == "blocked") | .card | strings]
           | unique | map(select($have[.] == null)))}
      # loop.json is written before its turn picks, and again only when it changes: a card in progress that its cards
      # do not name, picked at or after its last write (its mtime, at), is in progress too, on the kept belt or started,
      # and takes a slot: running counts it, building too unless others names it (cardsother(); bug: 0/4 slots beside it).
      | if (.running | type) == "number" then ([([$s.belt | arrays | .[] | objects | select(.landed != true and (.card | type) == "string" and $have[.card] != null and $ended[.card] == null) | {card, t: .pickedAt}]
            + [.started[] | .card as $c | {card: $c, t: ([$new[] | select(.card == $c and .step == "picked") | .time] | last)}])
          | unique_by(.card)[] | select((.card | IN($loop.cards[]) | not) and ((.t | fromdate?) // 0) >= $loop.at) | .card]) as $since
        | reduce (["running", $since], ["building", $since - $loop.others]) as [$k, $c] (.; if (.[$k] | type) == "number" then .[$k] += ($c | length) else . end) else . end
      # With no loop.json the loop does not run on this machine: its counts are not here to read, so none is given.
      | if $here then . else del(.building, .waitingCount, .running) end'
}
if [ -n "$times" ]; then snaptimesprint; exit; fi
if [ -z "$fresh" ] && [ -s "$KEPT" ]; then
  if snapdue; then
    # None of the reader's descriptors stays open in the writer (the engine's own stderr, LOGFD, too): a reader that
    # reads this one's output to its end (watch.py) would wait for the writer's build.
    # Nor the feed's stages file (CONVEYOR_SNAPSTAGES, snaptime): the feed does not wait for the writer's build.
    # Its stderr goes to SNAPLOG (snaplogkeep), not the caller's, which would keep that reader waiting.
    ( exec {LOGFD}>&-; exec {LOGFD}>/dev/null; unset CONVEYOR_SNAPSTAGES
      # shellcheck source=/dev/null # the engine's lib files, as below
      for l in $SNAPLIBS; do . "$HERE/lib/$l.sh" || exit 1; done; names && snapwriter ) < /dev/null > /dev/null 2>> "$SNAPLOG" 8>&- &
  fi
  snapprint; exit
fi
# shellcheck source=/dev/null # the engine's lib files SNAPLIBS names, in that order
for l in $SNAPLIBS; do . "$HERE/lib/$l.sh" || exit 1; done
names || exit 1
# A `watch` feed folder that does not exist (removed with its watch, #2214) is no feed: this build asks GitHub into
# SNAPGH and reads it, as a call with no feed does, not a missing ghreach as GitHub not reached.
[ -z "$GITHUB" ] || [ -d "$GITHUB" ] || GITHUB=
asked=$KEPT.$$.asked SNAPT0=${EPOCHREALTIME/[.,]/}
: > "$asked" && snapask "$asked" || { rm -f "$asked"; exit 1; }
[ -n "$GITHUB" ] || snaptime github "$SNAPT0"
( t=${EPOCHREALTIME/[.,]/}; flock -w 600 9 || { echo "conveyor: another snapshot build held $KEPT.lock for 600 s" >&2; exit 1; }
  snaptime lockWait "$t"
  { [ -s "$KEPT" ] && { [ -z "$fresh" ] || { [ -e "$asked" ] && [ "$KEPT" -nt "$asked" ]; }; }; } || snapkeep ) 9>>"$KEPT.lock"; rc=$?
rm -f "$asked"
[ "$rc" = 0 ] || exit "$rc"
snapprint
