# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh snapshot [--live|--part tests|heals|--fresh|--times]`: built by pylib.snapshot (snapbuild), sourced by
# conveyor.sh.
# A live reader uses snapshot.live.json. A full export adds the panels to snapshot.json.
# Its first four fields are
# snapshotAt (when the build that made it began, UTC), snapshotAge (its age in seconds as it is printed),
# recordsNewer (the card records changed after that build began: snapprint) and controlNewer (the control record
# changed after that build began); then, while a build since has failed, snapshotFailed {since, error} (snapfailed). The Board,
# Pulse and every watcher read the snapshot again and again: each built its own, and on a long history one build took
# a minute, with 12 to 35 of them running at once, so no reader got one before it stopped waiting.
# When an input changed after that build began (a record line, the retried lines, the control record, the files the
# stream watches beside them (watch.py STATE_FILES, but for foreman-notes: each print reads it), a card's answer,
# the read time of an empty issue list, ISSUESREAD, the test map or its run's progress (watch.py MAP_FILES),
# the pack, the map file the project keeps itself, the release run's record: snapinputs) or the kept snapshot is SNAPOLD seconds old
# (what counts on the clock alone, and an issues list asked of GitHub), one reader refreshes it under SNAPLOCK.
# It dates the snapshot when its build began and renames it into place. Other readers print the kept view.
# The feed waits for a busy lock or rest deadline and asks again. A clock check can reuse an unchanged view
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
# from SNAPGH, asked (github(), lib/github.sh; guardread()) before the lock is taken: a slow GitHub then never holds
# the lock, and with it every other writer (the stream's, which has its own GitHub folder), until it answers. One
# call asks at a time (SNAPGH.lock), and a call asks nothing when another one asked after it began (--fresh) or after
# the kept snapshot's build began (a refresh): two calls for one rebuild ask GitHub once.
KEPT=$ST/snapshot.json SNAPOLD=30 SNAPGAP=5 SNAPIDLE=900 SNAPGH=$ST/snapgh
SNAPLOCK=$KEPT.lock
# The stage times of each build that ends (snaptimesadd): one JSON line a build in SNAPTIMES, its last SNAPTIMESKEEP kept.
# A build the live feed kills at its limit gets its line from the feed, with the stages it finished (snaptime's
# CONVEYOR_SNAPSTAGES file). Both write with times_add (pylib/snapshot/facts.py), which reads SNAPTIMESKEEP from this
# file: keep it set once, to a number. snaptimesadd runs it as pylib.snapshot.facts by PYMOD (lib/records.sh) on argv:
# the state folder, then the lines; it exits 1 when they are not written.
# SNAPT holds this build's stages in microseconds, SNAPT0 when it began (EPOCHREALTIME, its decimal mark taken out).
# SNAPSTAGES: the stages of a line, in the order snaptimesadd writes them and snaptimesprint prints them.
SNAPT0='' SNAPTIMESKEEP=500 # read by pylib/snapshot/facts.py and snaporigin.test.sh
. "$HERE/lib/foremanfirst.sh" || exit 1 # who has a blocked card (snapprint)
SNAPLIBS='slots prompts control preset views snapshot issues pick testrun push flaky fulltest relskip testaction testdebug suiteplan patternscan testfiles testrules survey lane run machine install setup'
. "$HERE/lib/triage.sh" || exit 1
times=''
panel=full
case ${2-} in
  '') fresh='' ;;
  --live)
    [ "$#" = 2 ] || { [ "$#" = 3 ] && [ "$3" = --fresh ]; } || { echo 'usage: conveyor.sh snapshot --live [--fresh]' >&2; exit 2; }
    fresh=${3-} panel=live
    # Status reads the newer kept file without building panels or starting a cold live build.
    if [ "$1" != status ] || [ "$ST/snapshot.live.json" -nt "$KEPT" ]; then
      KEPT=$ST/snapshot.live.json
    fi ;;
  --part)
    [ "$#" = 3 ] && [[ $3 = tests || $3 = heals ]] || { echo 'usage: conveyor.sh snapshot --part tests|heals' >&2; exit 2; }
    fresh='' panel=$3 KEPT=$ST/snapshot.live.json ;;
  --output)
    [ "$#" = 3 ] || exit 2
    PYTHONPATH="$HERE" exec python3 -S -c "$PYMOD" pylib.snapshot.tabs "$ST" "$3" ;;
  --fresh) fresh=1 ;;
  --times) fresh='' times=1 ;;
  *) echo "usage: conveyor.sh snapshot [--fresh|--times|--live|--part tests|heals]" >&2; exit 2 ;;
esac
# shellcheck source=snapshot-inputs.sh
. "$HERE/commands/snapshot-inputs.sh" || exit 1
# GitHub's answers the next build reads (the feed's, or SNAPGH as snapask() asked them), with the landing pull request
# as prsync() brought it to GitHub's state ($LANDPR: snapask() runs it, and health reads it), as one sum, then the
# oldest readAt of the issues (none: -). KEPT.gh holds the kept snapshot's (snapkeep takes it before the build reads
# them) and is dated when that build ended. The sum leaves out each issue's readAt (when openissues() began
# the read), including in the loop's ISSUES. It changes on every ask, so with it the answers were never the same and
# an idle belt was built again on the clock alone (snapsame, which reads the oldest readAt apart). $LANDPR is not an
# input file (snapinputs): prsync() writes it at each ask, the same or not.
# A *.new file is left out: it is an answer still being written (`conveyor.sh github` moves it into place), which the
# build does not read.
snapghsum() {
  local f a=() s r issues=${GITHUB:-$SNAPGH}/issues
  for f in "${GITHUB:-$SNAPGH}"/*; do [[ $f = *.new ]] || [ ! -f "$f" ] || a+=("$f"); done
  [ ! -f "$ISSUES" ] || a+=("$ISSUES")
  s=$({ [ "${#a[@]}" = 0 ] || cat -- "${a[@]}" 2>/dev/null; cat -- "$LANDPR" 2>/dev/null; } | sed 's/"readAt":[[:space:]]*"[0-9T:Z.-]*"//g' | cksum)
  # Match snapissues() in pylib/snapshot/issues.py. An older copy must not hide a read that clears a hold.
  if [ -s "$issues" ] && [ -s "$ISSUES" ] && [ "$ISSUES" -nt "$issues" ]; then issues=$ISSUES; fi
  r=$(grep -o '"readAt":[[:space:]]*"[0-9T:Z-]*"' "$issues" 2>/dev/null | LC_ALL=C sort)
  r=${r%%$'\n'*}; r=${r%\"}; r=${r##*\"}; printf '%s %s\n' "$s" "${r:--}"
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
# record. A build compares a readAt with a time of theirs (a resumed split's line: snapshot/upnext/; a filed line: cards.py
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
# (surveyon(), lib/survey.sh). The next date from surveystate() in pylib/snapshot/suite.py moves at the end
# of the filing hour even if no input changed. With the survey off nothing of the snapshot moves at the hour,
# and the pack is read only then.
# Not when GitHub's limit (GHLIMIT, lib/ghlimit.sh) ended after KEPT's time: health's reason named it while it lasted,
# and its end changes no file (one jq, only while the file is there).
# Not when a ref of a remote (refs/remotes, or packed-refs, in main's git folder) is newer than KEPT: a push or fetch
# by hand moves only that, and the build reads it (atorigin(), lib/push.sh: queue.red leaves out a push fix whose
# commit origin holds). Bug: after `git push` by hand, the kept snapshot was redated with the stale queue.red.
snapsame() {
  local pf k on g
  # Live records and their folders change every second. Check the other card files on the clock.
  [ -z "$(find "$CARDS" "$CARDS/mainrun" -maxdepth 1 -type f ! -name '*.live' -newer "$KEPT" -print -quit 2>/dev/null)" ] \
    && g=$(git -C "$MAIN" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
    && [ -z "$(find "$g/refs/remotes" "$g/packed-refs" -newer "$KEPT" -print -quit 2>/dev/null)" ] \
    && read -r k _ < <(p_mtimes "$KEPT") \
    && { [ "$(printf '%(%Y%m%d%H)T' "$k")" = "$(printf '%(%Y%m%d%H)T' -1)" ] || { packget test.survey on && [ "$(surveyon "$on" 2>/dev/null)" = off ]; }; } \
    && { [ ! -e "$GHLIMIT" ] || [ "$(jq -r --argjson k "${k%%[.,]*}" '(.until | fromdateiso8601) as $u | $u > $k and $u <= now' "$GHLIMIT" 2>/dev/null)" != true ]; } \
    && { [ ! -e "$KEPT" ] || [ "$(jq -r --argjson win 600 'any(.health.githubJobs.cardChecks[]?; .unresolved != true and (.time | type == "string") and ((try (.time | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null) as $t | $t != null and ($t + $win) < now))' "$KEPT" 2>/dev/null)" != true ]; } \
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
    # What github() keeps (lib/github.sh), but the label times (labelled) only when an open issue names the label
    # (BUILT): the snapshot reads them only then, and each question is a program or more a build (t_snapexec).
    local i; : > "$SNAPGH/at" || exit 1
    if i=$(openissues "$FIELDS" 2>/dev/null); then printf '%s\n' "$i" > "$SNAPGH/issues.new" && mv -f "$SNAPGH/issues.new" "$SNAPGH/issues"
      flakyreopened "$SNAPGH/issues" || : # a flaky issue open again: its kept closing time goes (lib/flaky.sh)
    else rm -f "$SNAPGH/issues"; fi
    queuedfarkeep "$SNAPGH" # the other repositories' issues the waiting cards with no GitHub issue name
    local tt=github
    if declare -F _tracker_type >/dev/null 2>&1; then tt=$(_tracker_type); fi
    if [ "$tt" = github ]; then
      [[ $i != *"\"$BUILT\""* ]] || { labelled > "$SNAPGH/labelled.new" && mv -f "$SNAPGH/labelled.new" "$SNAPGH/labelled"; }
      local g=false r=false; ! ghok || g=true
      # Whether GitHub answers too (health's ghReached): the build reads SNAPGH as a feed, and a feed with no ghreach
      # reads as GitHub not reached. Health reads it only when signed in, so it is asked only then.
      [ "$g" = false ] || ! ghreach || r=true
      printf '%s\n' "$GHWHY" > "$SNAPGH/ghwhy.new" && mv -f "$SNAPGH/ghwhy.new" "$SNAPGH/ghwhy"
      echo "$g" > "$SNAPGH/gh.new" && mv -f "$SNAPGH/gh.new" "$SNAPGH/gh"
      echo "$r" > "$SNAPGH/ghreach.new" && mv -f "$SNAPGH/ghreach.new" "$SNAPGH/ghreach"
    else
      rm -f "$SNAPGH/labelled" "$SNAPGH/gh" "$SNAPGH/ghwhy" "$SNAPGH/ghreach"
    fi
    # The landing pull request's state, as github() brings it: health skips prsync() under a feed (lib/views.sh), so a
    # Foreman polling snapshots with no Board would never see a merge on GitHub (t_prmergedsnap).
    prsync
    cifeedsync "$SNAPGH" || exit 1
    hostclis due >/dev/null 2>&1 || :
    local c CTL_V; if ctlread 2>/dev/null; then c=$CTL_V; else c=null; fi
    ! anyguardon "$c" || guardread "$c" ask > /dev/null 2>&1 || :
  ) 9>>"$SNAPGH.lock"
}
# One build (under the lock), put in place by a rename and dated when it began (KEPT.at, kept: one build at a time
# dates it, and a file removed is one program more each build, t_snapexec); GitHub as snapask() asked it.
# The asked marker of a --fresh call whose process is gone is removed first: a call killed at its caller's time limit
# (watch.py SNAPSHOT_LIMIT) left its marker, and nothing else removes it. kill -0 is a builtin, so a build with no
# such marker runs no program more. It also fails for a pid it may not signal (another user's): that call, with its
# marker gone, builds its own after this one. Sweep dead writers' record counts and run flags under the same lock.
# KEPT.notes names the Foreman's plugin-bugs.md the build read its priceNotes and repeatNotes from (SNAPNOTES, snapshot()), written in
# place as the build reads it (no program more): once that file is newer than KEPT, snapprint gives only those notes
# whose lines it still holds.
# KEPTREAD holds how many lines each card had in the copy of the card records the kept snapshot's build took
# (`<count>\t<card>`, one card a line), put in place after the rename and dated then, so it is newer than the snapshot
# (recordsnow reads it): a card's line past its count came after that build's copy, whatever time it was stamped with.
# A line that waited for the records' lock was stamped before the build began and appended after the build copied the
# records, so its time alone left it out of both. Counts, not the records' size: a rewrite (retry or stop, moveout();
# quarantine(), lib/views.sh) takes lines out before a line appended late, which a size then put before it, and
# retry and stop take out every line of a card, so each other card's lines keep their count. quarantine() sets one
# line of a card aside and keeps its others: when it was counted (the build's own check sets aside a bad line the count
# took), that card's count is over its lines, and as many of its next lines are read only by their time.
# A `watch` feed folder (feed) removed while the build ran (#2214) leaves the build with no GitHub answers read from it
# (ghReached false): that build is not put in place, and fails. The folder and each file it held
# when the build began (had: `github` replaces each by a rename) are checked once the build ended. But for issues:
# `github` removes it when gh did not list them, from a feed still live, and a build that read none has no queue, as a
# build from that feed then has, so it is kept: watch.py's shutil.rmtree removes the files first and
# the folder last, so a folder still there can have lost ghreach before health read it, and a file still there was
# there for each read (the build is then whole, put in place even when the removal ends before the rename).
# snapfed <feed> [<file>...] -- true when the feed folder and each file named are still there (builtins only).
snapfed() { local f; [ -d "$1" ] || return 1; for f in "${@:2}"; do [ -e "$f" ] || return 1; done; }
# shellcheck source=snapshot-failure.sh
. "$HERE/commands/snapshot-failure.sh" || exit 1
# shellcheck source=snapshot-times.sh
. "$HERE/commands/snapshot-times.sh"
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
  if [ "$panel" = full ]; then SNAPARGS+=(panel=base); else SNAPARGS+=(panel=live); fi
  t=${EPOCHREALTIME/[.,]/}; snappy; rc=$?; snaptime python "$t"; return "$rc"
}
snapkeep() {
  local start=$EPOCHSECONDS end dur rest max rc
  snapmake; rc=$?
  end=$EPOCHSECONDS
  dur=$((end - start))
  rest=$((3 * dur))
  max=$((200 - dur))
  (( rest <= max )) || rest=$max
  (( rest >= SNAPGAP )) || rest=$SNAPGAP
  printf '%s\n' "$((end + rest))" > "$KEPT.rest" || return 1
  return "$rc"
}
snapmake() {
  local feed=$GITHUB n=$KEPT.$BASHPID rc GITHUB=${GITHUB:-$SNAPGH} a p c=$KEPTREAD.new g had=() e ep q w=$KEPTRUNS.new
  # SNAPLOCK serializes builds. Discard any unfinished publication before starting another.
  rm -f -- "$c" "$w" || return 1
  [ -z "$feed" ] || for a in "$feed"/*; do [[ $a = *.new ]] || [ "$a" = "$feed/issues" ] || [ ! -e "$a" ] || had+=("$a"); done
  for a in "$KEPT".*.asked "$KEPTREAD".* "$KEPTRUNS".* "$KEPTGHC".*; do
    case $a in
      "$KEPTREAD".*) p=${a#"$KEPTREAD".} ;;
      "$KEPTRUNS".*) p=${a#"$KEPTRUNS".} ;;
      "$KEPTGHC".*) p=${a#"$KEPTGHC".} ;;
      *) p=${a#"$KEPT".}; p=${p%.asked} ;;
    esac
    [[ $p =~ ^[0-9]+$ ]] && ! kill -0 "$p" 2>/dev/null && rm -f -- "$a"
  done
  g=$(snapsums)
  # The map file the project keeps itself, as this build reads it (test.map that names one: mapread(),
  # pylib/snapshot/testmap.py), and whether it is there (1 or 0), for snapinputs; none for no such map (off, or the
  # map Conveyor makes, in M already). Kept (KEPTMAP) only with the snapshot this build keeps, as KEPTRUNS is. Bug: a
  # failed build wrote it, so a map removed before that build counted as unchanged against the older kept snapshot.
  local tm='' m=$KEPTMAP.$BASHPID gl=$KEPTGHC.$BASHPID; packget test.map tm 2>/dev/null || tm=''
  case $tm in '' | off) tm='' ;; /*) ;; *) tm=$MAIN/$tm ;; esac
  { printf '%s\n' "$tm"; [ -z "$tm" ] || { [ -e "$tm" ] && echo 1 || echo 0; }; } > "$m" 2>/dev/null || rm -f "$m"
  snapghclist > "$gl" 2>/dev/null || rm -f "$gl"
  # Keep both presence flags with the snapshot so snapinputs sees removals too.
  {
    [ -e "$ST/bench/swe/runs.jsonl" ] && echo 1 || echo 0
    [ -e "$ST/record.error" ] && echo 1 || echo 0
  } > "$w" 2>/dev/null || rm -f "$w"
  # The build's stderr goes to KEPT.err (one build at a time: the lock), whose first line a failure records
  # (snapfailed), and to the caller's stderr as it is written (tee, waited for before KEPT.err is read). A notice the
  # build gives as it runs (that it is made anew, a set-aside record put back, the history not written) is no error:
  # the bash build gives it on fd SNAPSAY, the caller's stderr; pylib.snapshot gives it on stderr, which snapfailed
  # passes over. Either way the caller sees it before the build ends (#282), and a failure never records it.
  # A refresh writes to SNAPLOG. As with /dev/null, no reader sees its notices.
  # The Python build's snaptimes line (snappytimes) goes to KEPT.err alone, not to the caller's stderr.
  q=''; [ ! /dev/fd/2 -ef /dev/null ] && [ -z "${SNAPREFRESH:-}" ] || q=1
  exec {e}> >(tee -- "$KEPT.err" | grep --line-buffered -v '^snaptimes ' >&2) && ep=$! || return 1
  { : > "$KEPT.at" && SNAPQUIET=$q SNAPSAY=4 SNAPCOUNTS=$c SNAPNOTES=$KEPT.notes snapbuild > "$n" && [ -s "$n" ] \
    && { [ -z "$feed" ] || snapfed "$feed" "${had[@]}" || { echo "conveyor: the watch feed folder $feed or a file in it was removed during the snapshot build; it was not kept" >&2; false; }; } \
    && p=${EPOCHREALTIME/[.,]/} \
    && ( flock 7 && snapmode "$n" && touch -r "$KEPT.at" "$n" && mv -f "$n" "$KEPT" ) 7>>"$KEPT.pub.lock" \
    && snaptime publish "$p"; } 4>&2 2>&"$e"; rc=$?
  exec {e}>&-; wait "$ep" 2>/dev/null || :
  # A count that could not be taken leaves the last one, now older than the kept snapshot: recordsnow takes none.
  [ "$rc" != 0 ] || printf '%s\n' "$g" > "$KEPT.gh" || :
  if [ "$rc" = 0 ]; then [ ! -e "$c" ] || { mv -f "$c" "$KEPTREAD" && touch "$KEPTREAD"; } 2>/dev/null || :; [ ! -e "$SNAPFAIL" ] || rm -f "$SNAPFAIL"
    mv -f "$w" "$KEPTRUNS" 2>/dev/null || rm -f "$w" "$KEPTRUNS"
    mv -f "$m" "$KEPTMAP" 2>/dev/null || rm -f "$m" "$KEPTMAP"
    mv -f "$gl" "$KEPTGHC" 2>/dev/null || rm -f "$gl" "$KEPTGHC"
  else rm -f "$n" "$c" "$w" "$m" "$gl"; snapfailed "$rc"; fi
  snaptimesadd "$rc" "${SNAPWHY:-}"
  return "$rc"
}
# The feed waits outside the snapshot command. Zero means join the build lock, otherwise wait for rest.
snapdefer() {
  [ -z "${CONVEYOR_SNAPSTAGES:-}" ] || echo "$1" > "$CONVEYOR_SNAPSTAGES.owed"
}
snaprefresh() (
  local SNAPREFRESH=1 SNAPWAIT r t
  # Never ask GitHub while another build is running. A slow ask must leave the lock free for the feed.
  flock -n 9 || { snapdefer 0; return; }
  SNAPT0=${EPOCHREALTIME/[.,]/}
  if [ -z "$GITHUB" ]; then
    snapresting && return 0
    flock -u 9 || return 1
    snapask "$KEPT" nowait || return "$?"
    snaptime github "$SNAPT0"
    t=${EPOCHREALTIME/[.,]/}
    flock -n 9 || { snapdefer 0; return; }
    snaptime lockWait "$t"
  fi
  snapwanted || return 0
  if snapresting; then snapdefer "$SNAPWAIT"; return; fi
  r=; [ ! "$KEPTREAD" -nt "$KEPT" ] || r=1
  : > "$KEPT.checked" || return 1
  if ! snapinputs && snapsame; then
    touch -r "$KEPT.checked" "$KEPT.at" "$KEPT" && { [ -z "$r" ] || touch "$KEPTREAD"; }
    return
  fi
  snapkeep
) 9>>"$SNAPLOCK"
# Trim refresh messages only while neither a build nor a GitHub ask can append to the log.
SNAPLOG=$KEPT.log
snaplogkeep() {
  local a=() k g
  { exec {k}>>"$SNAPLOCK" {g}>>"$SNAPGH.lock"; } 2>/dev/null || return 0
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
# recordsNow (recordsnow) follows it. Its started cards join the belt before ended updates or removes rows.
# Their issues leave queue.next, order, holding, skipped and waiting, a card with no GitHub issue comes out of queue.cards, a main-red fix out of
# queue.red, and each of them out of queue.unserved, whose counts then name only what is still queued. A main-red fix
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
  # Close clears coverage but keeps the issue held against an in-flight pick.
  if LC_ALL=C grep -q '"covered":\[' "$KEPT"; then
    jf+="$ch"' | if $ch == null then . else (($ctl | fromjson? | .covered) // {}) as $cov
      | (.needsYou | objects | .covered | arrays) |= map(select((.issue // 0) == 0 or
          ((.issue | IN($ch[])) and $cov[.issue | tostring].sha == .sha))) end'
  fi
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
STEPSNOW=$'\n'$(<"$HERE/jq/stepsnow.jq") || { echo "conveyor: $HERE/jq/stepsnow.jq could not be read" >&2; exit 1; }
ENDEDNOW=$'\n'$(<"$HERE/jq/endednow.jq") || { echo "conveyor: $HERE/jq/endednow.jq could not be read" >&2; exit 1; }
# snapprint()'s filter, after the started cards, of the acts of each belt row whose card has a line since (snapacts()):
# land and fix the build read stay while the card's Test step's start is still its last start or closing line, and
# github is there while the card waits on GitHub, and shut when `shut` ends the card now. Bug: the row kept the build's
# acts, so the Board offered Stop, keep work and Start over on a card that began landing since (shut refuses it), and
# none on a card started since (shut takes it).
# done.step, on a row that has done, is the step its last line began, or file once it filed its slices (snapacts()'s
# begun). Bug: a card that went to wait
# for room under the cap since the build kept done.step land, so Stop now counted it as staying.
ACTSNOW=' | (.belt | arrays) |= map(if type == "object" and (.card | type) == "string" and ($r.acts[.card] | type) == "object"
    then $r.acts[.card] as $a | .acts = ([.acts | arrays | .[] | select($a.test == true and IN("land", "fix"))] + if $a.github == true then ["github"] else [] end + if $a.shut == true then ["shut"] else [] end)
      | (.done | objects) |= (.step = $a.begun) else . end)'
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
# snapprint()'s filter of a kept snapshot when recordsNow names blocked cards retried or replaced since (gone):
# each leaves health's and needsYou's waiting and blocked (but for the push item) and the held issues' reasons
# (open.held: its {kind: "card", step: "blocked"}), whether or not a card of its issue started since. Bug (#2699): after
# a retry that left the issue held (a Foreman's `retry --no-decision`) and the owner's release, `foreman status` said
# "card blocked: retry" until the next build, while retry said the issue had no card. An issue that the owner alone holds
# then moves from open.split's labelOrRule to its you, as openpart() (pylib/snapshot/snapopen.py) counts it. Bug: it
# stayed under labelOrRule until the next build. When every issue has its countIn, the issue's countIn moves too and
# open.split is their tally (SNAPDEFS), as the build gives both; bug: countIn stayed labelOrRule, so the Board's
# filters listed it there, and a card started since put the tally back.
GONENOW=' | $r.gone as $gone | ((.needsYou, .health) | objects | (.waiting, .blocked) | arrays) |= map(select(.push == true or (.card | IN($gone[]) | not)))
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
# snapprint()'s Foreman filter: says who has each kept card of needsYou.blocked while still blocked, appends newly blocked
# cards, with the Foreman or with why they need the owner, from recordsNow.blocked to needsYou.blocked (fromRecords: true), and removes those added cards from .belt
# so Pulse and the Board never draw one card as both running and blocked.
NOTESNOW=' (if ($r | type) == "object" and ($r.blocked | type) == "array" then [$r.blocked[].card] else null end) as $held
      | (.needsYou | objects | .blocked | arrays) |= noted($held)
      | if $held != null and (.needsYou | type) == "object" and (.needsYou.blocked | type) == "array"
        then [.needsYou.blocked[].card] as $kb | [$r.blocked[] | select((.foreman // .foremanWhy) != null and (.card | IN($kb[]) | not)) | . + bykept + {fromRecords: true}] as $add
          | .needsYou.blocked += $add
          | if $add != [] then ([$add[].card | strings]) as $ac | (.belt | arrays) |= map(select((.card | IN($ac[])) | not)) else . end
        else . end'
# recordsNow (<r>, recordsnow()) with acts: of each card with a line since (its lines), read from all its lines in the
# records, {shut, test, github, begun}, read by the build's own rules (keptacts(), pylib/snapshot/acts.py). shut: `shut` ends
# it now, as shutopen() decides (lib/stuck.sh, stuckstep() and shutends()). test: its last start or closing line is its
# Test step's start (testbegun(), skiprun()'s records part). begun: the step its last line began, or file once it
# filed its slices (begun(), pylib/snapshot/snapbelt.py). ACTSNOW sets them on the card's belt row.
# Include landings, push failures and pull request membership even when no card has a new line.
snapacts() { # <r>
  local ids a l
  ids=$(jq -r '"\"step\":\"landed\"", "\"step\":\"push\"", "\"step\":\"pushed\"", "\"step\":\"closed\"", "\"issue\":0,", (.lines[]? | "{\"card\":\"\(.)\",")' <<<"$1") || return 1
  # shellcheck source=/dev/null # the engine's lib files SNAPLIBS names, in build order
  for l in $SNAPLIBS; do . "$HERE/lib/$l.sh" || return 1; done
  names && snapfacts || return 1
  a=$(set -o pipefail
    { LC_ALL=C grep -F -- "$ids" "$STATE" || [ "$?" = 1 ]; } |
      PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.snapshot.acts "$ST" "$KEPT" "${SNAPARGS[@]}" 3<<<"$1") || return 1
  jq -c --slurpfile a <(printf '%s' "$a") '. + $a[0]
    | if .endBelt then . as $r
        | .landed += ([$r.endBelt | to_entries[] | select(.value.step == "push" and $r.ended[.key] and (.key | IN($r.loopCards[]) | not))] | length)
      else . end | del(.loopCards, .pushEnabled)' <<<"$1"
}
# The loop counts in r can change without a card line. So can the refs and push
# records that endedrows reads. For held rows snapissues reads the feed or
# the newer local queue with its retries. A running push reads a live log and pid.
snapactskey() {
  (set -o pipefail
    { p_filekeys "$STATE" "$RETRIED" "$ENDED" "$KEPT" "$CONTROL" "$MAINRED" "$PUSHED" "$ST/pushlast" "$LANDPR" "$MAIN/.conveyor/project.json" \
        "$TESTACTS/cards.json" "$GITHUB/issues" "$ISSUES" "$ISSUES.retry" &&
      git -C "$MAIN" for-each-ref --format='%(refname) %(objectname)' refs/heads refs/remotes &&
      git -C "$MAIN" remote -v &&
      printf '%s\n' "$r"; } | p_sha256)
}
# Publish the key sampled before snapacts with its result in one rename. A
# record appended during the correction must miss this entry on the next read.
# A result with pushTimed (endedrows()) is not kept: it can change with no change of the key.
snapupdate() {
  local rr key='' last cache=$KEPT.acts GITHUB=${GITHUB:-$SNAPGH}
  if [ ! -e "$PUSHING" ]; then
    if ! key=$(snapactskey); then
      echo "conveyor: cannot read inputs for $cache" >&2
      key=''
    elif [ -f "$cache" ]; then
      if { IFS= read -r last && [ "$last" = "$key" ] && IFS= read -r rr && [ -n "$rr" ]; } < "$cache"; then
        r=$rr
        return 0
      fi
    fi
  fi
  if rr=$(snapacts "$r") && [ -n "$rr" ]; then
    r=$rr
    if [ -n "$key" ] && [ ! -e "$PUSHING" ] && [[ $rr != *'"pushTimed":true'* ]]; then
      printf '%s\n' "$key" "$rr" > "$cache.$BASHPID" && mv -f "$cache.$BASHPID" "$cache" ||
        echo "conveyor: cannot save the snapshot correction in $cache" >&2
    fi
  else
    echo "conveyor: cannot update the kept snapshot from the card records" >&2
    [ "$r" != null ] || return 0
    # Keep the records-only counts and active picks when the build's closing rows are unavailable.
    rr=$(jq -c '. as $r | .started |= map(select($r.ended[.card] == null))
      | if .pushEnabled then .landed += ([.ended | to_entries[] | select(.value.step == "landed" and (.key | IN($r.loopCards[]) | not))] | length)
        else . end | del(.loopCards, .pushEnabled)' <<<"$r") && r=$rr
  fi
}
snapprint() {
  local k s m now newer=false ctl=false at rn='' r='' off=''
  [ "$panel" != live ] || rn='"recordsNow":null,'
  [ "$KEPTREAD" -nt "$KEPT" ] && off=$KEPTREAD
  k=$(p_filekey "$KEPT") && k=${k#* } && [[ $k =~ ^([0-9]+)[.,]([0-9]{3}) ]] || { echo "conveyor: cannot read $KEPT" >&2; return 1; }
  s=${BASH_REMATCH[1]} m=$((BASH_REMATCH[1] * 1000 + 10#${BASH_REMATCH[2]}))
  at=$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$s")
  # The shell's own test of the times (to the nanosecond, as find -newer): no program on each read.
  { [ "$STATE" -nt "$KEPT" ] || [ "$RETRIED" -nt "$KEPT" ]; } && newer=true; [ ! "$CONTROL" -nt "$KEPT" ] || ctl=true
  # Who has a blocked card (foremanhas(), lib/foremanfirst.sh) is read at each print, not by the build: it changes as
  # the Foreman's watcher renews or stops and as time passes, which change no input of the build. Each blocked card gets
  # foreman {note, ask, since}, or foremanWhy: those of recordsNow's blocked (a card blocked after the build began,
  # which then joins needsYou.blocked too, with who has it) and of the kept needsYou.blocked (below), the push item for a blocked fix too.
  # The notes and the questions go to jq as files ($fn, na; $ff, nf): as an argument, a long line is too long for one.
  local na='' nf='' rr
  if foremanstate; then nf="$FOREMANJQ"' def noted($held): map(if $held == null or (.card | IN($held[])) then foremanhas($ff[0]) else . end);'; fi
  [ -z "$FOREMANRAW" ] || na='(($fn | try fromjson catch null | objects) // {}) as $fn | '
  # recordsReadAt (epoch seconds, to the millisecond) is the clock just before recordsNow's read, never after it: the
  # Stop hook dates the read by it (keptblocked(), pylib/foreman/common.py). snapshotAt + snapshotAge cannot, as
  # snapshotAt is cut to the second and snapshotAge counts from the kept file's time to the millisecond.
  if [ "$newer" = true ] || [ "$SAYS" -nt "$KEPT" ]; then
    local ra; ra=${EPOCHREALTIME/[.,]/}; ra=$((10#$ra / 1000))
    r=$(recordsnow "$at" "$off" 2>/dev/null) && [ -n "$r" ] || r=null
  fi
  local readrows=$r
  r=${r:-null}
  snapupdate
  if [ -n "$readrows" ]; then
    [ -z "$nf" ] || [[ $r != *'"blocked":[{'* ]] || ! rr=$(jq -c --slurpfile ff <(printf '%s' "$FOREMANNOW") "$nf"' if (.blocked | type) == "array" then .blocked |= noted(null) else . end' <<<"$r") || r=$rr
    if [ "$readrows" != null ]; then readrows=$(jq -c 'del(.pushNow, .pushRows, .pushTimed, .ftCases, .ftRun)' <<<"$r"); fi
    printf -v rn '"recordsNow":%s,"recordsReadAt":%d.%03d,' "$readrows" $((ra / 1000)) $((ra % 1000))
  fi
  local sf; now=${EPOCHREALTIME/[.,]/}; now=$((10#$now / 1000)); m=$((now > m ? now - m : 0)); snapfailjson
  printf '{"snapshotAt":"%s","snapshotAge":%d.%03d,"recordsNewer":%s,"controlNewer":%s,%s%s%s' "$at" $((m / 1000)) $((m % 1000)) "$newer" "$ctl" "$sf" "$rn" "$summarybuild"
  # A card started since joins the belt (recordsNow's started) and its issue leaves the queue's lists, so it is not
  # shown in Queue and on the belt at once. One with no GitHub issue leaves the waiting cards (queue.cards: the entry
  # its picked line names, or its id among an entry's pins) and the main-red fix cards (queue.red: the commit its
  # picked line names), so the Rules tab's lanes do not give it a second lane. Neither goes by title: a fix's title
  # grows with the cases that fail on its commit before the pick, and two entries can share one. Its issue leaves the held issues
  # (open.held); held or queued, its countIn (open.issues: the Board's count filters) is belt and open.split the tally of countIn (with no countIn, the count
  # of the split it was held in goes to the belt's), as a build lists no issue on the belt as held or queued.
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
  # Who has each blocked card, from nf above: a card of the kept
  # needsYou.blocked says so while the records still hold it blocked (recordsNow's blocked, when the records are
  # newer than the build: a retry took its lines out). A card of recordsNow's blocked that was blocked after the
  # build began joins needsYou.blocked, fromRecords true as on the Board: Pulse and the Board's Needs you column read
  # only needsYou, so its note would else show nowhere but in Overview until the next build. foremanNoteAt: the newest note's since (null with none), which a retry leaves, and the lease's end (na): a Board that read no snapshot until then gets it too. The Board keeps it (foreman_notes).
  [ -z "$nf" ] || jf+="$kb | $nf$NOTESNOW"
  [ -z "$na" ] || jf+=' | .foremanNoteAt = ([$fn[] | objects | .since | strings | select(test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$"))] | max)'
  [[ $r != *'"lines":["'* ]] || jf+=$ASKSNOW; [[ $r != *'"steps":{"'* ]] || jf+=$STEPSNOW; [[ $r != *'"gone":["'* ]] || jf+=$GONENOW; [[ $r != *'"started":[{'* ]] || jf+="$kb"' | [$r.started[].issue | numbers | select(. > 0)] as $n
      | [(.queue | objects | (.next, .order, .holding, .waiting)), (.open | objects | .held) | arrays | .[] | objects | select(.followup == true) | .issue | numbers] as $kfu | .belt =(.belt // []) + ($r.started | map(select((.card | type) != "string" or $kbc[.card] == null) | . + bykept + {followup: (.cardKind == "followup" or ((.issue // 0) > 0 and (.issue | IN($kfu[]))))} | del(.mainRed, .entry)))
      | (.queue | objects | (.next, .order, .holding, .waiting, .skipped) | arrays) |= map(select((.issue | IN($n[])) | not))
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
  [[ $r != *'"endBelt":{'* ]] || jf+="$kb$ENDEDNOW"
  jf+=' | (.health | objects) += ($r.pushNow // {pushing: {unknown: "Cannot read push records"}, pushLast: null,
    pushError: null, pushFails: null, pushFailingSince: null, pushSlow: null, pushLate: null, unpushed: null, landingPr: null, landingMerged: null})'
  # The same records read supplies the push panel and its one actionable row, including a replacement fix.
  jf+=' | ($r.pushRows // []) as $pushes
    | (.needsYou | objects | .blocked | arrays) |=
        (map(select(.push != true and (.card | IN($pushes[].card) | not))) + $pushes)'
  # answered: the owner's answers to the Foreman's questions whose step worked in the last hour (FOREMANDONE).
  [ -z "$nf" ] || jf+=' | (.needsYou | objects | .blocked | arrays) |= map(if .push == true then foremanhas($ff[0]) else . end) | (.needsYou | objects | .answered) = $ff[0].done'
  [ -z "$am" ] || jf+=$ANSNOW; [[ $r != *'"acts":{"'* ]] || jf+=$ACTSNOW
  # Release and Shut change the waiting cards before the next build replaces the Board's snapshot.
  local heldargs=()
  if [ "$TESTACTS/cards.json" -nt "$KEPT" ]; then
    heldargs=(--slurpfile tc "$TESTACTS/cards.json")
    jf+=' | (INDEX($tc[0].cards[] | select(.held == true); .id)) as $heldcards
      | (.needsYou | objects | .heldCards | arrays) |= map(select($heldcards[.card]))
      | (.needsYou | objects | .covered | arrays) |= map(select((.issue // 0) > 0 or
          ($heldcards[.card] and $heldcards[.card].covered.sha == .sha)))'
  fi
  jf+=' | if ($r.ftCases | type) == "array" and ($r.ftRun | type) == "object" and ((.fullTest | objects | .last | objects | {time, started, sha, id}) == $r.ftRun) then (.fullTest | objects | .last | objects).cases = $r.ftCases else . end'
  # recordsNow and the filter go by file (-f) too: either can be more than one argument may be (Linux: 128 KiB). Both are written by printf, a builtin (#2609).
  triage "$SNAPDEFS"'$rs[0] as $r | '"$na$jf" "${heldargs[@]}" --slurpfile rs <(printf '%s' "${r:-null}") --rawfile fn <(printf '%s' "$FOREMANRAW") --slurpfile ff <(printf '%s' "${FOREMANNOW:-null}") --rawfile am <(printf '%s' "$am") --rawfile ctl <(printf '%s' "$ct") --slurpfile d "$HERE/lib/control-defaults.json" --rawfile pb <(printf '%s' "$pb") "$KEPT" | tail -c +2
}
# A retry resumes work. A push after a failed filing leaves the card blocked (rows.jq filingfail).
RECENDS='| ($new | group_by(.card)
    | map(reduce .[] as $x (null;
        if $x.step == "pushed" and . != null and (. | filingfail) then .
        elif $x.step == "issue" and $x.result == "ok" and . == null then $x
        elif $x.step | IN("landed", "closed", "blocked", "pushed") then $x
        elif $x.step == "picked" or (.step == "blocked" and ($x.step | IN("brief", "build", "fix", "review", "test", "start"))) then null
        else . end) | select(. != null))) as $ends
  | ($ends | INDEX(.card)) as $ended'
# The sibling a split part is blocked on (waitsOn, as needsYou.blocked has it): Retry of the part retries that
# sibling, so the Board offers no Retry fresh on it (panels/needs.js). Its blocked line names it (partshut(),
# lib/partwait.sh); a card blocked before the build has it from the kept needsYou.blocked.
RECWAITS=' | ([$s.needsYou | objects | .blocked | arrays | .[] | objects | select((.card | type) == "string" and (.waitsOn | type) == "string")
  | {key: .card, value: .waitsOn}] | from_entries) as $won'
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
# running, the running loop's count at its last write (loop.json, run(): running is every card of it in progress, in
# review and in its Test step too), building and running each with each card in progress (on the kept belt and not
# landed, or in started) that loop.json's cards do not name, picked at or after loop.json's last write (turnsay()
# writes it when counts or state change, so a read between a pick and the next write can have the
# card on the belt but not in the count), building not with one loop.json's others names (a `land-branch` card the
# loop counted in building already, cardsother(); bug: one picked in the second of that write counted twice, 2/4 slots
# for one card), null when no process of that loop lives, and left out when there is no
# loop.json (the loop does not run on this machine, so there is no count of it here to read); landed, the
# count of landed cards waiting for push on the kept belt plus those snapacts adds from the closing rows,
# except cards loop.json still names (running counts them until the next update); started,
# each card picked since that the kept belt does not hold and still in the records, as a
# belt card {card, issue, name, title, step (from its last step line, as rows.jq names it, roughly), stepAt, landed
# false, fromRecords true: it is in no full build yet, so it has no track, model or cost; lane and cardKind: those its
# picked line names, else null (lib/cardlanes.sh), so the Board's belt shows its lane at once (as it joins the kept
# belt, snapprint() adds followup, as a build gives it: true when its kind is followup or the kept queue's next, order,
# holding or waiting, or the kept open.held (an issue a rule skipped), lists its issue as a follow-up, so the Board's
# follow-up counts keep a card that moves from Queue to the belt); mainRed and entry: the
# main commit (redpick()) and the Tests page entry (testpick()) its picked line names, else null}; steps, {card: {step,
# at}} of each card the kept belt holds with a step line since and no closing line since: its step as started gives it,
# and at, the time of that step line (STEPSNOW); ended, {card: {step, at}} of kept or newly picked cards
# with a closing line since (ENDEDNOW replaces or removes their rows); lines, each card with a line
# since (one the kept snapshot names stuck has moved on: the Foreman's watcher, recheck(); one of the kept
# needsYou.asks no longer waits on the question kept: ASKSNOW leaves it out); asked, each card whose last line since
# is a decision line, with that line's time (ASKSNOW keeps the ask of that time); gone, each card the kept snapshot holds
# blocked (health's blocked and waiting, needsYou's, and the held issues' card reasons) that retry gave back
# or land-branch replaced (GONENOW leaves it out; the archive moves no blocked card). Nothing is
# printed when the pack names no owner. A line since is one stamped at <snapshotAt> or later, or a card's line past
# that card's count in <counts> (KEPTREAD, snapkeep): a line stamped before the build began that waited for the
# records' lock is appended after the build copied them. A line the snapshot may hold (of the second the build began,
# or appended before its copy) is read again: a card is listed once. Counts that cannot be read are taken as none
# given: only the times count. The rule "Push when a card lands" is the control record's now (as ctlread() reads it,
# lib/control.sh: its defaults under it, null when it does not read), not the kept snapshot's: a card that lands after
# the owner turned the rule on is counted.
# Only the lines since are read whole: a line's first "time" field is its own (line(), lib/records.sh).
recordsnow() { # <snapshotAt> [<counts>]
  local p at b=null YES LINTYES o c=/dev/null tc=/dev/null mr=/dev/null here=true
  [ ! -e "$MAINRED" ] || mr=$MAINRED
  [ ! -e "$TESTACTS/cards.json" ] || tc=$TESTACTS/cards.json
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
      # A result can cross the snapshot boundary. Keep its start and count reviews in record order.
      if (e == "review") reviews[c]++
      if (e == "start") {
        # The reply that caused a fix can precede the kept snapshot.
        if (p && reply[c] != "" && index($0, "\"of\":\"fix\"")) print reply[c]
        delete reply[c]
        sub(/^{/, "{\"roundNow\":" (reviews[c]+1) ",")
        prior[c] = p ? "" : $0
      } else if (e ~ /^(build|fix|review|lint|fit|test|land|decision|rebase|blocked)$/) {
        reply[c] = (!p && e ~ /^(build|fix|rebase)$/ && index($0, "\"doneWhen\"")) ? $0 : ""
        if (p && prior[c] != "") print prior[c]
        delete prior[c]
      }
      if (p) print }' "$STATE" \
    | jq -cnR --slurpfile k "$KEPT" --argjson loop "$b" --argjson here "$here" --arg yes "$YES" --arg lintyes "$LINTYES" --arg priv "$PRIVSHUT" --arg ownshut "$OWNSHUT" --arg engshut "$ENGSHUT" --rawfile ids <(LC_ALL=C grep -o '^{"card":"[^"]*"' "$STATE") \
      --slurpfile tc "$tc" --slurpfile mr "$mr" --rawfile ctl "$c" --slurpfile d "$HERE/lib/control-defaults.json" "$(sed -n '/^def replaced:/,/;$/p; /^def filingfail:/,/;$/p; /^def checkfailed:/p; /^def stepname:/p; /^def tobeshut(/p; /^def lateststart:/,/;$/p' "$HERE/jq/rows.jq")"'
      '"$(sed -n '/^ *def sixsteps(/,/end);$/p' "$HERE/jq/track.jq")"'
      ($tc[0] + $mr[0] | replaced) as $replaced |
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
      '"$RECENDS$RECWAITS"'
      | '"$RECPARTS"'([$s.health | objects | (.blocked, .waiting) | arrays | .[] | objects | select((.card | type) == "string")
            | select($have[.card] != null and $ended[.card] == null) | ({card, issue, name: (.name // $names[.card]), title: $titles[.card], reason, since, waitsOn: $won[.card]} + recpart)]
          + [$ends[] | select(.step == "blocked") | ({card, issue, name: $names[.card], title: $titles[.card], reason, since: .time, waitsOn: ((.waitsOn | strings) // null)} + recpart)]
          | map(select($replaced[.card] == null))) as $all
      | ([$s.belt | arrays | .[] | objects | select(.card | type == "string")] | INDEX(.card)) as $onbelt
      # Of the lines since of one card, its last step line (stepline, null with none) and the step that line $l puts it in,
      # as rows.jq names it, roughly (stepof; null with none).
      # A decision line: the card waits for the answer of the owner (lib/decision.sh); the build start line after the answer puts it in its build again.
      # A pass before the first review (before: "review", pretest(), lib/cardland.sh) goes on to that review, not to the landing.
      # A run held for a machine fault (test held, cardfailed(), lib/cardland.sh) waits in its Test step for the repair
      # or another run, as a build reads its live step (bug: the kept row went from tests to landing).
      | def stepline: lateststart // (map(select(.step | IN("brief", "build", "decision", "fix", "rebase", "review", "test"))) | last);
        def stepof($l): if $l == null then null elif $l.step == "start" then $l.of | stepname elif $l.step == "brief" then "build" elif $l.step == "decision" then "decision" elif $l.step | IN("build", "fix", "rebase") then "review"
            elif $l.step == "test" then (if $l.result == "fail" then "fix" elif $l.result == "held" then "tests" elif $l.before == "review" then "review" else "landing" end)
            elif $l.result == "GO" then "tests" elif $l.result == "NO-GO" then "fix" else "review" end;
        def roundof($l): if $l.step == "start" and $l.of == "review" then $l.roundNow else null end;
        # Continue the track from the session that the gate checks. A lint fix can straddle the snapshot.
        def sessionAt($l; $row):
          if ($l.of == "lint" and $l.before == "review") or $l.of == "fix" then
            $row.track as $t
            | (if $t.at == 2 or $t.steps[2].state == "done" then 2 else 0 end) as $base
            | (if $row.step == "fix" and $t.at == 0 then "review" else null end) as $gate
            | sixsteps(map(if .step == "lint" then .gate = .lint.gate else .checkFailed = checkfailed end); $base; $gate)
            | {sessionAt: .cur, replyFix: .rc}
          else null end;
        def yes: (.reason | type) == "string" and (.reason | startswith($yes) or startswith($lintyes));
        # Not blocked: a card about to be closed as shut (tobeshut, jq/rows.jq), as health() leaves it out (lib/views.sh):
        # the Foreman reads this list in place of health.blocked (pylib/foreman/common_wake.py).
        {blocked: [$all[] | select((yes or tobeshut([$priv, $ownshut, $engshut])) | not)], waiting: [$all[] | select(yes) | . + {sentence: (.reason | if startswith($lintyes) then ltrimstr($lintyes) else ltrimstr($yes) end)}],
         building: $loop.building, waitingCount: $loop.waiting, running: $loop.running,
         landed: ([$s.belt | arrays | .[] | objects | select(.landed == true and .step == "push" and (.card | type) == "string" and $have[.card] != null and $ended[.card] == null) | .card]
           | map(select(IN($loop.cards // [] | .[]) | not)) | unique | length),
         ended: ([$ends[] | {key: .card, value: {step, at: .time}}] | from_entries),
         started: [$new | group_by(.card)[] | select(any(.step == "picked") and $have[.[0].card] != null and $onbelt[.[0].card] == null)
             | (map(select(.step == "picked")) | last) as $p | stepline as $l
             | {card: .[0].card, issue: $p.issue, name: $names[.[0].card], title: $titles[.[0].card], lane: ($p.lane // null), cardKind: ($p.cardKind // null),
                mainRed: ($p.mainRed // null), entry: ($p.entry // null), step: (stepof($l) // "brief"), review: roundof($l), stepAt: ($l.time // last.time), landed: false, fromRecords: true}],
         steps: ([$new | group_by(.card)[] | select($onbelt[.[0].card] != null and $ended[.[0].card] == null) | stepline as $l | select($l != null)
           | {key: .[0].card, value: ({step: stepof($l), at: $l.time, review: roundof($l), before: $l.before}
               + sessionAt($l; $onbelt[.[0].card]))}] | from_entries),
         lines: ([$new[].card] | unique),
         asked: ([$new | group_by(.card)[] | last | select(.step == "decision") | {key: .card, value: .time}] | from_entries),
         gone: ([$s.health | objects | (.blocked, .waiting) | arrays | .[] | objects | .card | strings]
           + [$s.needsYou | objects | (.blocked, .waiting) | arrays | .[] | objects | select(.push != true) | .card | strings]
           + [$s.open | objects | .held | arrays | .[] | objects | .reasons | arrays | .[] | objects | select(.kind == "card" and .step == "blocked") | .card | strings]
           | unique | map(select($have[.] == null or $replaced[.] != null)))}
      | if $ends == [] then . else .loopCards = ($loop.cards // []) | .pushEnabled = ($push != false)
          | .endClosed = ([$new[] | select(.step == "issue" and .result == "ok") | .issue] | unique) end
      # loop.json can lag behind a pick: a card in progress that its cards
      # do not name, picked at or after its last write (its mtime, at), is in progress too, on the kept belt or started,
      # and takes a slot: running counts it, building too unless others names it (cardsother(); bug: 0/4 slots beside it).
      | if (.running | type) == "number" then ([([$s.belt | arrays | .[] | objects | select(.landed != true and (.card | type) == "string" and $have[.card] != null and $ended[.card] == null) | {card, t: .pickedAt}]
            + [.started[] | select($ended[.card] == null) | .card as $c | {card: $c, t: ([$new[] | select(.card == $c and .step == "picked") | .time] | last)}])
          | unique_by(.card)[] | select((.card | IN($loop.cards[]) | not) and ((.t | fromdate?) // 0) >= $loop.at) | .card]) as $since
        | reduce (["running", $since], ["building", $since - $loop.others]) as [$k, $c] (.; if (.[$k] | type) == "number" then .[$k] += ($c | length) else . end) else . end
      # With no loop.json the loop does not run on this machine: its counts are not here to read, so none is given.
      | if $here then . else del(.building, .waitingCount, .running) end'
}
# shellcheck source=snapshot-reply.sh
. "$HERE/commands/snapshot-reply.sh" || exit 1
if [ -n "$times" ]; then snaptimesprint; exit; fi
# A second cold reader joins the first before asking GitHub, even if its ask has already finished.
if [ -z "$fresh" ] && [ ! -s "$KEPT" ]; then
  exec {cold}>>"$KEPT.wait.lock" && flock -w 600 "$cold" || { echo "conveyor: could not join the first build of $KEPT" >&2; exit 1; }
fi
refresh='' keptread='' summarybuild=''
if [ -z "$fresh" ] && [ -s "$KEPT" ]; then
  keptread=1
  # Either build can fail after the latest save. snapfailjson checks the failure against KEPT.
  if [ "$1" = status ]; then
    for failure in "$ST/snapshot.json.failed" "$ST/snapshot.live.json.failed"; do
      if [ "$failure" -nt "$SNAPFAIL" ]; then SNAPFAIL=$failure; fi
    done
  fi
  # A raw archive scan can take minutes. Keep the slow panels and overlay recordsNow until the builder releases the lock.
  # When only the rules changed, the summaries of the older rules still answer: refresh as usual.
  if [ "$panel" = live ] && [ -e "$ST/state.db.build.lock" ] && ! flock -n 8 8<"$ST/state.db.build.lock"; then
    summarybuild='"summaryBuilding":true,'
    if ! python3 -S "$HERE/pylib/state.py" "$ST" old-rules; then
      if [ -n "${CONVEYOR_SNAPREFRESH:-}" ]; then
        snapdefer 1
        exit
      fi
      snapreply; exit
    fi
  fi
  # A feed event can precede publication of the input markers. Check those only under the build lock.
  if [ "$1" != status ] && [ "${CONVEYOR_SNAPWHY:-}" != kept ] && { [ -n "${CONVEYOR_SNAPWHY:-}" ] || snapwanted; }; then refresh=1
  elif [ "$panel" = live ]; then snapreply; exit
  fi
fi
# shellcheck source=/dev/null # the engine's lib files SNAPLIBS names, in that order
for l in $SNAPLIBS; do . "$HERE/lib/$l.sh" || exit 1; done
names || exit 1
# A `watch` feed folder that does not exist (removed with its watch, #2214) is no feed: this build asks GitHub into
# SNAPGH and reads it, as a call with no feed does, not a missing ghreach as GitHub not reached.
[ -z "$GITHUB" ] || [ -d "$GITHUB" ] || GITHUB=
if [ -n "$keptread" ]; then
  if [ -n "$refresh" ]; then
    snaprefresh 2>> "$SNAPLOG"; rc=$?
    snaplogkeep
    if [ "$rc" != 0 ] && [ "$rc" != 3 ]; then
      echo "conveyor: snapshot refresh failed, see $SNAPLOG" >&2
      [ -z "${CONVEYOR_SNAPREFRESH:-}" ] || exit "$rc"
    fi
    # The feed reads the view separately, including each publication during the build.
    [ -z "${CONVEYOR_SNAPREFRESH:-}" ] || exit 0
  fi
  snapreply; exit
fi
asked=$KEPT.$$.asked SNAPT0=${EPOCHREALTIME/[.,]/}
: > "$asked" && snapask "$asked" || { rm -f "$asked"; exit 1; }
[ -n "$GITHUB" ] || snaptime github "$SNAPT0"
( t=${EPOCHREALTIME/[.,]/}; flock -w 600 9 || { echo "conveyor: another snapshot build held $SNAPLOCK for 600 s" >&2; exit 1; }
  snaptime lockWait "$t"
  { [ -s "$KEPT" ] && { [ -z "$fresh" ] || { [ -e "$asked" ] && [ "$KEPT" -nt "$asked" ]; }; }; } || snapkeep ) 9>>"$SNAPLOCK"; rc=$?
rm -f "$asked"
[ "$rc" = 0 ] || exit "$rc"
snapreply
